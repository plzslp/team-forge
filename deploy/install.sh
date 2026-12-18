#!/usr/bin/env bash
set -euo pipefail

deploy_dir=/home/ubuntu/teamforge
state_dir=/var/lib/teamforge-deploy
systemd_dir=/etc/systemd/system
deploy_command=/usr/local/sbin/teamforge-deploy
repository=ghcr.io/plzslp/team-forge
work_dir=''
backup_stage_dir=''
state_files=(healthy-image healthy-digest pending-digest rollback-image rollback-digest failed-digest manual-mode)

log() { printf '%s\n' "$*"; }
fail() { log "ERROR: $*" >&2; exit 1; }
cleanup() {
    if [[ -n "$work_dir" ]]; then rm -rf "$work_dir"; fi
    if [[ -n "$backup_stage_dir" ]]; then rm -rf "$backup_stage_dir"; fi
}
compose() {
    docker compose --project-directory "$deploy_dir" --env-file "$deploy_dir/.env" \
        -f "$deploy_dir/docker-compose.yml" "$@"
}
image_digest() {
    docker buildx imagetools inspect "$1" --format '{{json .Manifest}}' \
        | jq -er '.digest | select(test("^sha256:[0-9a-f]{64}$"))'
}
require_local_image() {
    [[ "$1" =~ ^sha256:[0-9a-f]{64}$ ]] || fail '복구 이미지 ID가 올바르지 않습니다.'
    docker image inspect "$1" >/dev/null || fail '복구할 이미지가 로컬에 없습니다.'
}
require_inactive_deployment() {
    if systemctl is-active --quiet teamforge-deploy.timer \
        || systemctl is-active --quiet teamforge-deploy.service; then
        fail '배포 타이머를 중지하고 실행 중인 배포가 끝난 후 다시 실행하세요.'
    fi
}
archive_state() {
    local destination file
    destination="$1"
    mkdir -p "$destination"
    for file in "${state_files[@]}"; do
        if [[ -f "$state_dir/$file" ]]; then cp -p "$state_dir/$file" "$destination/$file"; fi
    done
}
save_state() {
    printf '%s\n' "$2" > "$state_dir/$1.tmp"
    mv "$state_dir/$1.tmp" "$state_dir/$1"
}
clear_deployment_state() {
    local file
    for file in "${state_files[@]}"; do
        if [[ "$file" != manual-mode ]]; then rm -f "$state_dir/$file"; fi
    done
}
initialize_deployment_state() {
    local candidate digest container_id expected_id running_id status
    candidate="$1"
    digest="$2"
    container_id="$(compose ps -a -q app)"
    [[ -n "$container_id" ]] || fail '설치한 app 컨테이너를 확인할 수 없습니다.'
    expected_id="$(docker image inspect --format '{{.Id}}' "$candidate")"
    running_id="$(docker inspect --format '{{.Image}}' "$container_id")"
    status="$(docker inspect --format '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$container_id")"
    [[ "$expected_id" == "$running_id" && "$status" == 'running healthy' ]] \
        || fail '선택한 이미지의 정상 기동을 확인할 수 없습니다. 자동 배포는 일시 정지 상태입니다.'
    clear_deployment_state
    save_state healthy-image "$candidate"
    save_state healthy-digest "$digest"
    rm -f "$state_dir/manual-mode"
}
restore_previous() {
    local backup_dir previous_image archive_dir
    backup_dir="$deploy_dir/install-backup"
    [[ -f "$backup_dir/docker-compose.yml" && -f "$backup_dir/previous-image" ]] \
        || fail '최초 설치 백업이 없습니다.'
    previous_image="$(cat "$backup_dir/previous-image")"
    require_local_image "$previous_image"
    archive_dir="$(mktemp -d "$backup_dir/rollback-state.XXXXXX")"
    archive_state "$archive_dir"
    save_state manual-mode "rollback $previous_image"
    cp -p "$backup_dir/docker-compose.yml" "$deploy_dir/docker-compose.yml"
    TEAMFORGE_IMAGE="$previous_image" compose up --detach --no-build --pull never app
    clear_deployment_state
    log '기존 Compose와 이미지로 앱을 다시 실행했습니다. 자동 배포는 재설치 전까지 일시 정지됩니다.'
    log "앱 로그와 접속 상태를 확인하세요. 이전 배포 상태: $archive_dir"
}
install_deployment() {
    local release_sha release_digest production_digest candidate container_id previous_image backup_dir asset
    release_sha="$1"
    [[ "$release_sha" =~ ^[0-9a-f]{40}$ ]] || fail '게시된 이미지의 전체 커밋 SHA 40자를 입력하세요.'
    require_inactive_deployment
    backup_dir="$deploy_dir/install-backup"
    [[ ! -e "$backup_dir" ]] || fail 'install-backup이 이미 있습니다. 복구하거나 기존 백업을 다른 이름으로 보관한 후 다시 실행하세요.'
    [[ -f "$deploy_dir/docker-compose.yml" ]] || fail '기존 docker-compose.yml이 없습니다.'

    docker compose version >/dev/null
    docker buildx version >/dev/null
    release_digest="$(image_digest "$repository:$release_sha")"
    production_digest="$(image_digest "$repository:production")"
    [[ "$release_digest" == "$production_digest" ]] || fail 'SHA 이미지와 production 이미지가 다릅니다.'
    candidate="$repository@$release_digest"

    container_id="$(compose ps -a -q app)"
    [[ -n "$container_id" ]] || fail '복구할 기존 app 컨테이너가 없습니다.'
    previous_image="$(docker inspect --format '{{.Image}}' "$container_id")"
    require_local_image "$previous_image"

    # 설치 파일도 이미지와 동일한 커밋에서 내려받는다. .env는 기존 VM 파일을 사용한다.
    work_dir="$(mktemp -d)"
    for asset in docker-compose.yml deploy/deploy.sh deploy/teamforge-deploy.service deploy/teamforge-deploy.timer; do
        curl --fail --location --silent --show-error \
            "https://raw.githubusercontent.com/plzslp/team-forge/$release_sha/$asset" \
            --output "$work_dir/${asset##*/}"
    done
    bash -n "$work_dir/deploy.sh"
    TEAMFORGE_IMAGE="$candidate" docker compose --project-directory "$deploy_dir" \
        --env-file "$deploy_dir/.env" -f "$work_dir/docker-compose.yml" config --quiet
    docker pull "$candidate"

    # 같은 파일시스템에서 백업을 완성한 뒤 원자적으로 공개한다.
    backup_stage_dir="$(mktemp -d "$deploy_dir/.install-backup.XXXXXX")"
    cp -p "$deploy_dir/docker-compose.yml" "$backup_stage_dir/docker-compose.yml"
    printf '%s\n' "$previous_image" > "$backup_stage_dir/previous-image"
    archive_state "$backup_stage_dir/deployment-state"
    mv -T -- "$backup_stage_dir" "$backup_dir"
    backup_stage_dir=''
    save_state manual-mode "install $candidate"
    install -m 0644 "$work_dir/docker-compose.yml" "$deploy_dir/docker-compose.yml"
    chmod 600 "$deploy_dir/.env"
    if ! TEAMFORGE_IMAGE="$candidate" compose up --detach --no-build --pull never --wait --wait-timeout 240 app; then
        log '후보 이미지 기동 실패: 기존 앱으로 복구합니다.' >&2
        restore_previous
        return 1
    fi

    install -m 0755 "$work_dir/deploy.sh" "$deploy_command"
    install -m 0644 "$work_dir/teamforge-deploy.service" "$systemd_dir/teamforge-deploy.service"
    install -m 0644 "$work_dir/teamforge-deploy.timer" "$systemd_dir/teamforge-deploy.timer"
    systemctl daemon-reload
    # 선택한 digest를 기준으로 인계한다. 설치 중에는 production을 다시 배포하지 않는다.
    initialize_deployment_state "$candidate" "$release_digest"
    # 타이머가 즉시 서비스를 호출하더라도 설치 종료까지 배포 잠금으로 교체를 막는다.
    if ! systemctl enable --now teamforge-deploy.timer; then
        save_state manual-mode "install $candidate"
        systemctl disable --now teamforge-deploy.timer 2>/dev/null || true
        fail '타이머를 활성화하지 못했습니다. 백업으로 복구한 뒤 재설치하세요.'
    fi
    systemctl list-timers teamforge-deploy.timer
    log "설치를 완료했습니다. 최초 설치 백업: $backup_dir"
}
main() {
    [[ "$#" -eq 1 ]] || fail '사용법: sudo bash install.sh <전체 커밋 SHA|rollback>'
    [[ "$(id -u)" == 0 ]] || fail 'sudo로 실행하세요.'
    for command in docker jq curl flock systemctl; do command -v "$command" >/dev/null; done
    [[ -f "$deploy_dir/.env" ]] || fail 'VM의 기존 .env 파일이 없습니다.'
    cd "$deploy_dir"
    umask 077
    trap cleanup EXIT
    mkdir -p "$state_dir"
    exec 8> "$state_dir/install.lock"
    flock --nonblock 8 || fail '다른 설치 또는 복구가 실행 중입니다.'
    if [[ "$1" == rollback ]]; then
        systemctl disable --now teamforge-deploy.timer 2>/dev/null || true
    fi
    require_inactive_deployment
    exec 9> "$state_dir/deploy.lock"
    flock --nonblock 9 || fail '다른 설치 또는 배포가 실행 중입니다.'
    if [[ "$1" == rollback ]]; then
        restore_previous
    else
        install_deployment "$1"
    fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi

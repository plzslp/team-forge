#!/usr/bin/env bash
set -euo pipefail

deploy_dir="${TEAMFORGE_DEPLOY_DIR:-/home/ubuntu/teamforge}"
repository="${TEAMFORGE_IMAGE_REPOSITORY:-ghcr.io/plzslp/team-forge}"
state_dir="${STATE_DIRECTORY:-/var/lib/teamforge-deploy}"
wait_timeout="${TEAMFORGE_DEPLOY_TIMEOUT:-240}"

log() { printf '%s %s\n' "$(date --iso-8601=seconds)" "$*"; }
save() {
    printf '%s\n' "$2" > "$state_dir/$1.tmp"
    mv "$state_dir/$1.tmp" "$state_dir/$1"
}
read_state() { if [[ -f "$state_dir/$1" ]]; then cat "$state_dir/$1"; fi; }
compose() {
    TEAMFORGE_IMAGE="$1" docker compose --project-directory "$deploy_dir" \
        --env-file "$deploy_dir/.env" -f "$deploy_dir/docker-compose.yml" "${@:2}"
}
healthy() {
    local container
    container="$(compose "$1" ps -a -q app)" || return 1
    [[ -n "$container" ]] && [[ "$(docker inspect --format \
        '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$container")" == 'running healthy' ]]
}
start() {
    compose "$1" up --detach --no-build --pull never --wait --wait-timeout "$wait_timeout" app
}
accept() {
    save healthy-image "$repository@$1"
    save healthy-digest "$1"
    rm -f "$state_dir/pending-digest" "$state_dir/rollback-image" "$state_dir/rollback-digest" "$state_dir/failed-digest"
    log "Deployment healthy: $1"
}
recover() {
    local pending previous previous_digest
    pending="$(read_state pending-digest)"
    previous="$(read_state rollback-image)"
    previous_digest="$(read_state rollback-digest)"
    [[ -n "$pending" && -n "$previous" ]] || return 1
    log "Restoring previous image: $previous"
    if start "$previous" && healthy "$previous"; then
        save healthy-image "$previous"
        if [[ -n "$previous_digest" ]]; then
            save healthy-digest "$previous_digest"
        else
            rm -f "$state_dir/healthy-digest"
        fi
        save failed-digest "$pending"
        rm -f "$state_dir/pending-digest" "$state_dir/rollback-image" "$state_dir/rollback-digest"
        log "Rollback healthy; rejected digest will be skipped: $pending"
    else
        log 'ERROR: rollback failed; pending state preserved for the next run. Check the database and container logs.'
        return 1
    fi
}

[[ "$wait_timeout" =~ ^[1-9][0-9]*$ ]] || { log 'Invalid deployment timeout'; exit 1; }
for command in docker jq flock timeout; do command -v "$command" >/dev/null; done
[[ -f "$deploy_dir/.env" && -f "$deploy_dir/docker-compose.yml" ]]
umask 077
mkdir -p "$state_dir"
exec 9> "$state_dir/deploy.lock"
flock --nonblock 9 || exit 0

# 중간에 VM이나 서비스가 종료되었다면 먼저 진행 중이던 배포를 마무리한다.
pending="$(read_state pending-digest)"
if [[ -n "$pending" ]]; then
    target="$repository@$pending"
    target_id="$(docker image inspect --format '{{.Id}}' "$target" 2>/dev/null || true)"
    container="$(compose "$target" ps -a -q app)"
    running_id=''
    if [[ -n "$container" ]]; then running_id="$(docker inspect --format '{{.Image}}' "$container")"; fi
    if [[ -n "$target_id" && "$running_id" == "$target_id" ]] && healthy "$target"; then
        accept "$pending"
    else
        recover
    fi
fi

previous="$(read_state healthy-image)"
if [[ -z "$previous" ]]; then
    # 기존 버전에는 healthcheck가 없으므로 최초 1회 새 버전을 수동 배포해야 한다.
    if ! healthy "$repository:production"; then
        log 'ERROR: first deploy an image with the readiness healthcheck and confirm it is healthy.'
        exit 1
    fi
    container="$(compose "$repository:production" ps -a -q app)"
    previous="$(docker inspect --format '{{.Image}}' "$container")"
    save healthy-image "$previous"
fi

# 레지스트리 오류나 이미지 다운로드 실패 시 실행 중인 컨테이너를 건드리지 않는다.
digest="$(timeout 60 docker buildx imagetools inspect "$repository:production" \
    --format '{{json .Manifest}}' | jq -er '.digest | select(test("^sha256:[0-9a-f]{64}$"))')"
if [[ "$digest" == "$(read_state failed-digest)" ]]; then exit 0; fi
target="$repository@$digest"
if [[ "$digest" == "$(read_state healthy-digest)" ]]; then
    if healthy "$target"; then exit 0; fi
    log 'ERROR: current deployment is unhealthy. Check the application and database; no new image to deploy.'
    exit 1
fi

log "Pulling candidate: $target"
timeout 300 docker pull "$target"
save rollback-image "$previous"
save rollback-digest "$(read_state healthy-digest)"
save pending-digest "$digest"
if start "$target" && healthy "$target"; then
    accept "$digest"
else
    log "ERROR: candidate failed readiness: $digest"
    recover
    exit 1
fi

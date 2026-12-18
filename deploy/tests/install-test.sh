#!/usr/bin/env bash
set -euo pipefail

installer="$(cd "$(dirname "$0")/.." && pwd)/install.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/bin"
export PATH="$scratch/bin:$PATH"
export INSTALLER_SCRIPT="$installer"
export TEST_CASE_DIR="$scratch/case"
export TMPDIR="$TEST_CASE_DIR/tmp"
MOCK_REAL_CP="$(command -v cp)"
export MOCK_REAL_CP
MOCK_ASSET_DIR="$(dirname "$installer")"
MOCK_DIGEST="sha256:$(printf 'b%.0s' {1..64})"
MOCK_OLD_ID="sha256:$(printf 'a%.0s' {1..64})"
MOCK_NEW_ID="sha256:$(printf 'c%.0s' {1..64})"
MOCK_STALE_DIGEST="sha256:$(printf 'd%.0s' {1..64})"
release_sha="$(printf 'e%.0s' {1..40})"
export MOCK_ASSET_DIR MOCK_DIGEST MOCK_OLD_ID MOCK_NEW_ID MOCK_STALE_DIGEST
export INSTALLER_RUNNER="$scratch/run-install.sh"
export INSTALLER_RELEASE_SHA="$release_sha"

cat > "$scratch/run-install.sh" <<'WRAPPER'
#!/usr/bin/env bash
source "$INSTALLER_SCRIPT"
deploy_dir="$TEST_CASE_DIR/app"
state_dir="$TEST_CASE_DIR/state"
systemd_dir="$TEST_CASE_DIR/systemd"
deploy_command="$TEST_CASE_DIR/sbin/teamforge-deploy"
main "$@"
WRAPPER

cat > "$scratch/bin/id" <<'MOCK'
#!/usr/bin/env bash
printf '0\n'
MOCK
cat > "$scratch/bin/systemctl" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$TEST_CASE_DIR/systemctl.log"
if [[ "$1" == is-active ]]; then
    if [[ "$MOCK_MODE" == active ]]; then exit 0; fi
    [[ "$3" == teamforge-deploy.timer && -f "$TEST_CASE_DIR/timer-active" ]]
    exit
fi
if [[ "$1" == daemon-reload && "$MOCK_MODE" == unit-failure ]]; then exit 1; fi
if [[ "$1" == start ]]; then echo 'Installer must not query production through a service start'; exit 1; fi
if [[ "$1" == disable ]]; then rm -f "$TEST_CASE_DIR/timer-active"; fi
if [[ "$1" == enable ]]; then
    # 타이머 활성화가 즉시 배포를 호출해도 설치 종료 전에는 앱을 교체할 수 없다.
    if flock --nonblock "$TEST_CASE_DIR/state/deploy.lock" true; then exit 1; fi
    [[ "$(cat "$TEST_CASE_DIR/state/healthy-digest")" == "$MOCK_DIGEST" ]]
    [[ ! -f "$TEST_CASE_DIR/state/manual-mode" && ! -f "$TEST_CASE_DIR/state/pending-digest" ]]
    if [[ "$MOCK_MODE" == concurrent-operations ]]; then
        # 인계 시점에 별도 프로세스로 설치와 복구를 시도해 경쟁 조건을 재현한다.
        calls_before="$(wc -l < "$TEST_CASE_DIR/systemctl.log")"
        if bash "$INSTALLER_RUNNER" rollback > "$TEST_CASE_DIR/concurrent-rollback.log" 2>&1; then exit 1; fi
        if bash "$INSTALLER_RUNNER" "$INSTALLER_RELEASE_SHA" > "$TEST_CASE_DIR/concurrent-install.log" 2>&1; then exit 1; fi
        [[ "$(wc -l < "$TEST_CASE_DIR/systemctl.log")" -eq "$calls_before" ]]
    fi
    [[ "$MOCK_MODE" != timer-failure ]] || exit 1
    if [[ "$MOCK_MODE" == production-moves ]]; then touch "$TEST_CASE_DIR/production-moved"; fi
    touch "$TEST_CASE_DIR/timer-active"
    TEAMFORGE_DEPLOY_DIR="$TEST_CASE_DIR/app" STATE_DIRECTORY="$TEST_CASE_DIR/state" bash "$MOCK_ASSET_DIR/deploy.sh"
fi
MOCK
cat > "$scratch/bin/curl" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
[[ "$MOCK_MODE" != download-failure ]] || exit 1
output=''
url=''
while [[ "$#" -gt 0 ]]; do
    case "$1" in
        --output) output="$2"; shift 2 ;;
        https:*) url="$1"; shift ;;
        *) shift ;;
    esac
done
asset="${url##*/}"
if [[ "$asset" == docker-compose.yml ]]; then
    printf '# new compose\n' > "$output"
else
    cp "$MOCK_ASSET_DIR/$asset" "$output"
fi
MOCK
cat > "$scratch/bin/docker" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
case "$1" in
    buildx)
        if [[ "$2" == version ]]; then exit 0; fi
        [[ "$MOCK_MODE" != registry-failure ]] || exit 1
        printf '%s\n' "$4" >> "$TEST_CASE_DIR/registry-lookups"
        digest="$MOCK_DIGEST"
        if [[ "$MOCK_MODE" == digest-mismatch && "$4" == *:production ]]; then digest="$MOCK_OLD_ID"; fi
        if [[ -f "$TEST_CASE_DIR/production-moved" && "$4" == *:production ]]; then digest="$MOCK_STALE_DIGEST"; fi
        printf '{"digest":"%s"}\n' "$digest"
        ;;
    inspect)
        if [[ "$3" == '{{.Image}}' ]]; then
            if [[ "$MOCK_MODE" == bad-image-id ]]; then printf 'invalid\n'; else cat "$TEST_CASE_DIR/image"; fi
        else
            cat "$TEST_CASE_DIR/health"
        fi
        ;;
    image)
        [[ "$MOCK_MODE" != missing-image ]] || exit 1
        if [[ "${3:-}" == --format ]]; then printf '%s\n' "$MOCK_NEW_ID"; fi
        ;;
    pull) [[ "$MOCK_MODE" != pull-failure ]] ;;
    compose)
        if [[ "$2" == version ]]; then exit 0; fi
        while [[ "$1" != ps && "$1" != up && "$1" != config ]]; do shift; done
        if [[ "$1" == config ]]; then exit 0; fi
        if [[ "$1" == ps ]]; then
            [[ " $* " == *' -a '* ]] || exit 2
            if [[ "$MOCK_MODE" != missing-container ]]; then printf 'container\n'; fi
            exit 0
        fi
        printf '%s\n' "$TEAMFORGE_IMAGE" >> "$TEST_CASE_DIR/starts"
        if [[ "$TEAMFORGE_IMAGE" == *"@$MOCK_DIGEST" && "$MOCK_MODE" != wrong-image ]]; then
            printf '%s\n' "$MOCK_NEW_ID" > "$TEST_CASE_DIR/image"
        else
            printf '%s\n' "$MOCK_OLD_ID" > "$TEST_CASE_DIR/image"
        fi
        printf 'running healthy\n' > "$TEST_CASE_DIR/health"
        if [[ "$TEAMFORGE_IMAGE" == *"@$MOCK_DIGEST" && "$MOCK_MODE" == candidate-failure ]]; then exit 1; fi
        ;;
    *) exit 2 ;;
esac
MOCK
cat > "$scratch/bin/cp" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
destination="${@: -1}"
if [[ "$destination" == "$TEST_CASE_DIR/app/.install-backup."*/docker-compose.yml ]]; then
    if [[ "$MOCK_MODE" == backup-write-failure ]]; then exit 1; fi
    if [[ "$MOCK_MODE" == backup-interrupted ]]; then
        "$MOCK_REAL_CP" "$@"
        [[ "$(readlink "/proc/$PPID/exe")" == */bash ]] || exit 2
        touch "$TEST_CASE_DIR/backup-interrupted"
        # 자신의 설치 프로세스만 종료해 EXIT trap이 실행되지 않는 중단을 재현한다.
        exec 8>&- 9>&-
        kill -KILL "$PPID"
        exit 137
    fi
fi
exec "$MOCK_REAL_CP" "$@"
MOCK
chmod +x "$scratch/bin/"*

reset_case() {
    rm -rf "$TEST_CASE_DIR"
    mkdir -p "$TEST_CASE_DIR/app" "$TEST_CASE_DIR/systemd" "$TEST_CASE_DIR/sbin" "$TEST_CASE_DIR/tmp"
    printf '# old compose\n' > "$TEST_CASE_DIR/app/docker-compose.yml"
    touch "$TEST_CASE_DIR/app/.env" "$TEST_CASE_DIR/starts" "$TEST_CASE_DIR/systemctl.log" "$TEST_CASE_DIR/registry-lookups"
    printf '%s\n' "$MOCK_OLD_ID" > "$TEST_CASE_DIR/image"
    printf 'running healthy\n' > "$TEST_CASE_DIR/health"
    export MOCK_MODE=''
}
expect_failure() {
    if bash "$scratch/run-install.sh" "$@"; then echo 'Expected installation failure'; exit 1; fi
}
assert_not_enabled() { ! grep -q '^enable ' "$TEST_CASE_DIR/systemctl.log"; }

reset_case
# 재설치 전의 오래된 상태가 선택한 후보의 배포 기준에 섞이지 않아야 한다.
mkdir -p "$TEST_CASE_DIR/state"
printf '%s\n' "$MOCK_OLD_ID" > "$TEST_CASE_DIR/state/healthy-image"
printf '%s\n' "$MOCK_STALE_DIGEST" > "$TEST_CASE_DIR/state/healthy-digest"
printf '%s\n' "$MOCK_STALE_DIGEST" > "$TEST_CASE_DIR/state/pending-digest"
printf '%s\n' "$MOCK_OLD_ID" > "$TEST_CASE_DIR/state/rollback-image"
printf '%s\n' "$MOCK_STALE_DIGEST" > "$TEST_CASE_DIR/state/failed-digest"
bash "$scratch/run-install.sh" "$release_sha"
grep -q '^enable --now teamforge-deploy.timer$' "$TEST_CASE_DIR/systemctl.log"
[[ -f "$TEST_CASE_DIR/systemd/teamforge-deploy.service" && -x "$TEST_CASE_DIR/sbin/teamforge-deploy" ]]
[[ "$(cat "$TEST_CASE_DIR/app/install-backup/previous-image")" == "$MOCK_OLD_ID" ]]
[[ "$(cat "$TEST_CASE_DIR/app/docker-compose.yml")" == '# new compose' ]]
[[ "$(cat "$TEST_CASE_DIR/state/healthy-digest")" == "$MOCK_DIGEST" ]]
[[ ! -f "$TEST_CASE_DIR/state/pending-digest" && ! -f "$TEST_CASE_DIR/state/failed-digest" ]]
[[ "$(cat "$TEST_CASE_DIR/app/install-backup/deployment-state/pending-digest")" == "$MOCK_STALE_DIGEST" ]]
[[ "$(wc -l < "$TEST_CASE_DIR/registry-lookups")" -eq 2 && "$(wc -l < "$TEST_CASE_DIR/starts")" -eq 1 ]]
expect_failure "$release_sha"
printf '%s\n' "$MOCK_STALE_DIGEST" > "$TEST_CASE_DIR/state/pending-digest"
bash "$scratch/run-install.sh" rollback
[[ "$(cat "$TEST_CASE_DIR/app/docker-compose.yml")" == '# old compose' ]]
[[ "$(tail -n 1 "$TEST_CASE_DIR/starts")" == "$MOCK_OLD_ID" ]]
[[ -f "$TEST_CASE_DIR/state/manual-mode" && ! -f "$TEST_CASE_DIR/state/healthy-image" && ! -f "$TEST_CASE_DIR/state/pending-digest" ]]
if TEAMFORGE_DEPLOY_DIR="$TEST_CASE_DIR/app" STATE_DIRECTORY="$TEST_CASE_DIR/state" bash "$MOCK_ASSET_DIR/deploy.sh"; then
    echo 'Manual rollback must remain paused until reinstallation'; exit 1
fi
mv "$TEST_CASE_DIR/app/install-backup" "$TEST_CASE_DIR/first-install-backup"
bash "$scratch/run-install.sh" "$release_sha"
[[ "$(cat "$TEST_CASE_DIR/state/healthy-digest")" == "$MOCK_DIGEST" && ! -f "$TEST_CASE_DIR/state/manual-mode" ]]
echo 'PASS: selected image handoff, old state archival, paused rollback and reinstallation'

reset_case
export MOCK_MODE=production-moves
bash "$scratch/run-install.sh" "$release_sha"
[[ -f "$TEST_CASE_DIR/production-moved" ]]
[[ "$(cat "$TEST_CASE_DIR/state/healthy-digest")" == "$MOCK_DIGEST" ]]
[[ "$(cat "$TEST_CASE_DIR/image")" == "$MOCK_NEW_ID" && "$(wc -l < "$TEST_CASE_DIR/registry-lookups")" -eq 2 ]]
echo 'PASS: production changes during installation do not replace the selected image'

reset_case
export MOCK_MODE=concurrent-operations
bash "$scratch/run-install.sh" "$release_sha"
# 동시 요청은 systemctl을 호출하기 전에 거절되어야 한다.
if grep -q '^disable ' "$TEST_CASE_DIR/systemctl.log"; then
    echo 'Concurrent rollback changed the timer during installation'
    exit 1
fi
[[ "$(cat "$TEST_CASE_DIR/app/docker-compose.yml")" == '# new compose' ]]
grep -q '다른 설치 또는 복구가 실행 중입니다.' "$TEST_CASE_DIR/concurrent-rollback.log"
grep -q '다른 설치 또는 복구가 실행 중입니다.' "$TEST_CASE_DIR/concurrent-install.log"
export MOCK_MODE=''
bash "$scratch/run-install.sh" rollback
[[ "$(cat "$TEST_CASE_DIR/app/docker-compose.yml")" == '# old compose' ]]
[[ "$(grep -E '^(enable|disable) ' "$TEST_CASE_DIR/systemctl.log" | tail -n 1)" == 'disable --now teamforge-deploy.timer' ]]
echo 'PASS: install lock prevents timer changes during handoff and allows rollback after installation exits'

for mode in backup-write-failure backup-interrupted; do
    reset_case
    export MOCK_MODE="$mode"
    expect_failure "$release_sha"
    [[ ! -e "$TEST_CASE_DIR/app/install-backup" && ! -f "$TEST_CASE_DIR/state/manual-mode" ]]
    [[ "$(cat "$TEST_CASE_DIR/app/docker-compose.yml")" == '# old compose' && ! -s "$TEST_CASE_DIR/starts" ]]
    assert_not_enabled
    stages=("$TEST_CASE_DIR/app/".install-backup.*)
    if [[ "$mode" == backup-interrupted ]]; then
        [[ -f "$TEST_CASE_DIR/backup-interrupted" && -f "${stages[0]}/docker-compose.yml" ]]
        [[ ! -f "${stages[0]}/previous-image" ]]
    else
        [[ ! -e "${stages[0]}" ]]
    fi
    export MOCK_MODE=''
    bash "$scratch/run-install.sh" "$release_sha"
    [[ "$(cat "$TEST_CASE_DIR/app/install-backup/previous-image")" == "$MOCK_OLD_ID" ]]
    [[ "$(cat "$TEST_CASE_DIR/app/install-backup/docker-compose.yml")" == '# old compose' ]]
    echo "PASS: $mode does not publish an incomplete backup or prevent reinstallation"
done

for mode in active registry-failure digest-mismatch missing-container bad-image-id missing-image download-failure pull-failure; do
    reset_case
    export MOCK_MODE="$mode"
    expect_failure "$release_sha"
    [[ ! -e "$TEST_CASE_DIR/app/install-backup" && ! -s "$TEST_CASE_DIR/starts" ]]
    [[ "$(cat "$TEST_CASE_DIR/app/docker-compose.yml")" == '# old compose' ]]
    assert_not_enabled
    echo "PASS: $mode leaves the existing application unchanged"
done

reset_case
export MOCK_MODE=candidate-failure
expect_failure "$release_sha"
[[ "$(cat "$TEST_CASE_DIR/app/docker-compose.yml")" == '# old compose' ]]
[[ "$(tail -n 1 "$TEST_CASE_DIR/starts")" == "$MOCK_OLD_ID" ]]
assert_not_enabled
echo 'PASS: failed first deployment restores the old Compose and image'

for mode in unit-failure wrong-image; do
    reset_case
    export MOCK_MODE="$mode"
    expect_failure "$release_sha"
    assert_not_enabled
    [[ -f "$TEST_CASE_DIR/app/install-backup/previous-image" && -f "$TEST_CASE_DIR/state/manual-mode" ]]
    echo "PASS: $mode keeps automation paused and backup available"
done

reset_case
export MOCK_MODE=timer-failure
expect_failure "$release_sha"
[[ ! -f "$TEST_CASE_DIR/timer-active" && -f "$TEST_CASE_DIR/state/manual-mode" ]]
echo 'PASS: timer activation failure pauses automation'

reset_case
expect_failure invalid-sha
expect_failure rollback
[[ ! -s "$TEST_CASE_DIR/starts" ]]
echo 'PASS: invalid SHA and missing rollback backup are rejected'

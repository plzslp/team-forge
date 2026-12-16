#!/usr/bin/env bash
set -euo pipefail

installer="$(cd "$(dirname "$0")/.." && pwd)/install.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/bin"
export PATH="$scratch/bin:$PATH"
export INSTALLER_SCRIPT="$installer"
export TEST_CASE_DIR="$scratch/case"
MOCK_ASSET_DIR="$(dirname "$installer")"
MOCK_DIGEST="sha256:$(printf 'b%.0s' {1..64})"
MOCK_OLD_ID="sha256:$(printf 'a%.0s' {1..64})"
release_sha="$(printf 'e%.0s' {1..40})"
export MOCK_ASSET_DIR MOCK_DIGEST MOCK_OLD_ID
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
if [[ "$1" == is-active ]]; then [[ "$MOCK_MODE" == active ]]; exit; fi
if [[ "$1" == start ]]; then
    # 설치 스크립트가 잠금을 놓아야 실제 자동 배포 서비스도 실행할 수 있다.
    flock --nonblock "$TEST_CASE_DIR/state/deploy.lock" true
    if [[ "$MOCK_MODE" == concurrent-operations ]]; then
        # 인계 시점에 별도 프로세스로 설치와 복구를 시도해 경쟁 조건을 재현한다.
        calls_before="$(wc -l < "$TEST_CASE_DIR/systemctl.log")"
        if bash "$INSTALLER_RUNNER" rollback > "$TEST_CASE_DIR/concurrent-rollback.log" 2>&1; then exit 1; fi
        if bash "$INSTALLER_RUNNER" "$INSTALLER_RELEASE_SHA" > "$TEST_CASE_DIR/concurrent-install.log" 2>&1; then exit 1; fi
        [[ "$(wc -l < "$TEST_CASE_DIR/systemctl.log")" -eq "$calls_before" ]]
    fi
    [[ "$MOCK_MODE" != service-failure ]] || exit 1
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
        digest="$MOCK_DIGEST"
        if [[ "$MOCK_MODE" == digest-mismatch && "$4" == *:production ]]; then digest="$MOCK_OLD_ID"; fi
        printf '{"digest":"%s"}\n' "$digest"
        ;;
    inspect)
        if [[ "$MOCK_MODE" == bad-image-id ]]; then printf 'invalid\n'; else printf '%s\n' "$MOCK_OLD_ID"; fi
        ;;
    image) [[ "$MOCK_MODE" != missing-image ]] ;;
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
        if [[ "$TEAMFORGE_IMAGE" == *"@$MOCK_DIGEST" && "$MOCK_MODE" == candidate-failure ]]; then exit 1; fi
        ;;
    *) exit 2 ;;
esac
MOCK
chmod +x "$scratch/bin/"*

reset_case() {
    rm -rf "$TEST_CASE_DIR"
    mkdir -p "$TEST_CASE_DIR/app" "$TEST_CASE_DIR/systemd" "$TEST_CASE_DIR/sbin"
    printf '# old compose\n' > "$TEST_CASE_DIR/app/docker-compose.yml"
    touch "$TEST_CASE_DIR/app/.env" "$TEST_CASE_DIR/starts" "$TEST_CASE_DIR/systemctl.log"
    export MOCK_MODE=''
}
expect_failure() {
    if bash "$scratch/run-install.sh" "$@"; then echo 'Expected installation failure'; exit 1; fi
}
assert_not_enabled() { ! grep -q '^enable ' "$TEST_CASE_DIR/systemctl.log"; }

reset_case
bash "$scratch/run-install.sh" "$release_sha"
grep -q '^enable --now teamforge-deploy.timer$' "$TEST_CASE_DIR/systemctl.log"
[[ -f "$TEST_CASE_DIR/systemd/teamforge-deploy.service" && -x "$TEST_CASE_DIR/sbin/teamforge-deploy" ]]
[[ "$(cat "$TEST_CASE_DIR/app/install-backup/previous-image")" == "$MOCK_OLD_ID" ]]
[[ "$(cat "$TEST_CASE_DIR/app/docker-compose.yml")" == '# new compose' ]]
expect_failure "$release_sha"
bash "$scratch/run-install.sh" rollback
[[ "$(cat "$TEST_CASE_DIR/app/docker-compose.yml")" == '# old compose' ]]
[[ "$(tail -n 1 "$TEST_CASE_DIR/starts")" == "$MOCK_OLD_ID" ]]
echo 'PASS: installation, backup preservation, lock release and manual rollback'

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

reset_case
export MOCK_MODE=service-failure
expect_failure "$release_sha"
assert_not_enabled
[[ -f "$TEST_CASE_DIR/app/install-backup/previous-image" ]]
echo 'PASS: bootstrap service failure keeps the timer disabled and backup available'

reset_case
expect_failure invalid-sha
expect_failure rollback
[[ ! -s "$TEST_CASE_DIR/starts" ]]
echo 'PASS: invalid SHA and missing rollback backup are rejected'

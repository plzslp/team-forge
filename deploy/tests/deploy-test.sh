#!/usr/bin/env bash
set -euo pipefail

script="$(cd "$(dirname "$0")/.." && pwd)/deploy.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/bin"
export PATH="$scratch/bin:$PATH"
export TEAMFORGE_DEPLOY_DIR="$scratch/app"
export STATE_DIRECTORY="$scratch/state"
export MOCK_DIR="$scratch/mock"
MOCK_DIGEST="sha256:$(printf 'b%.0s' {1..64})"
MOCK_OLD_ID="sha256:$(printf 'a%.0s' {1..64})"
MOCK_NEW_ID="sha256:$(printf 'c%.0s' {1..64})"
previous_digest="sha256:$(printf 'd%.0s' {1..64})"
export MOCK_DIGEST MOCK_OLD_ID MOCK_NEW_ID

cat > "$scratch/bin/docker" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
case "$1" in
    buildx)
        printf 'lookup\n' >> "$MOCK_DIR/registry-lookups"
        [[ "${MOCK_MODE:-}" != registry-failure ]] || exit 1
        printf '{"digest":"%s"}\n' "$MOCK_DIGEST"
        ;;
    pull)
        [[ "${MOCK_MODE:-}" != pull-failure ]] || exit 1
        if [[ "${MOCK_MODE:-}" == pull-interrupted ]]; then
            # 이 mock을 실행한 자신의 timeout 프로세스만 종료해 다운로드 중단을 재현한다.
            [[ "$(readlink "/proc/$PPID/exe")" == */timeout ]] || exit 2
            touch "$MOCK_DIR/pull-interrupted"
            kill -TERM "$PPID"
            exit 143
        fi
        ;;
    image)
        printf '%s\n' "$MOCK_NEW_ID"
        ;;
    inspect)
        if [[ "$3" == '{{.Image}}' ]]; then cat "$MOCK_DIR/image";
        else cat "$MOCK_DIR/health"; fi
        ;;
    compose)
        while [[ "$1" != ps && "$1" != up ]]; do shift; done
        if [[ "$1" == ps ]]; then printf 'container\n'; exit 0; fi
        printf '%s\n' "$TEAMFORGE_IMAGE" >> "$MOCK_DIR/starts"
        if [[ "$TEAMFORGE_IMAGE" == *"@$MOCK_DIGEST" ]]; then
            printf '%s\n' "$MOCK_NEW_ID" > "$MOCK_DIR/image"
            if [[ "${MOCK_MODE:-}" == candidate-failure || "${MOCK_MODE:-}" == rollback-failure ]]; then
                printf 'running unhealthy\n' > "$MOCK_DIR/health"
                exit 1
            fi
        else
            [[ "${MOCK_MODE:-}" != rollback-failure ]] || exit 1
            printf '%s\n' "$MOCK_OLD_ID" > "$MOCK_DIR/image"
        fi
        printf 'running healthy\n' > "$MOCK_DIR/health"
        ;;
    *) exit 2 ;;
esac
MOCK
chmod +x "$scratch/bin/docker"

reset_case() {
    rm -rf "$STATE_DIRECTORY" "$MOCK_DIR"
    mkdir -p "$STATE_DIRECTORY" "$MOCK_DIR" "$TEAMFORGE_DEPLOY_DIR"
    touch "$TEAMFORGE_DEPLOY_DIR/.env" "$TEAMFORGE_DEPLOY_DIR/docker-compose.yml" "$MOCK_DIR/starts" "$MOCK_DIR/registry-lookups"
    printf '%s\n' "$MOCK_OLD_ID" > "$MOCK_DIR/image"
    printf 'running healthy\n' > "$MOCK_DIR/health"
    export MOCK_MODE=''
}
expect_failure() { if bash "$script" "$@"; then echo 'Expected deployment failure'; exit 1; fi; }
assert_starts() { [[ "$(wc -l < "$MOCK_DIR/starts")" -eq "$1" ]]; }

reset_case
bash "$script"
[[ "$(cat "$STATE_DIRECTORY/healthy-digest")" == "$MOCK_DIGEST" ]]
bash "$script"
assert_starts 1
echo 'PASS: successful deploy and unchanged digest'

reset_case
printf '%s\n' "$MOCK_DIGEST" > "$STATE_DIRECTORY/healthy-digest"
expect_failure
assert_starts 0
echo 'PASS: equal digest does not hide a different running image'

reset_case
printf 'rollback\n' > "$STATE_DIRECTORY/manual-mode"
printf '%s\n' "$MOCK_DIGEST" > "$STATE_DIRECTORY/pending-digest"
expect_failure
assert_starts 0
[[ ! -s "$MOCK_DIR/registry-lookups" && -f "$STATE_DIRECTORY/pending-digest" ]]
echo 'PASS: manual operation prevents stale recovery and registry lookup'

reset_case
printf '%s\n' "$MOCK_DIGEST" > "$STATE_DIRECTORY/failed-digest"
expect_failure --retry-failed "$previous_digest"
[[ "$(cat "$STATE_DIRECTORY/failed-digest")" == "$MOCK_DIGEST" ]]
assert_starts 0
bash "$script" --retry-failed "$MOCK_DIGEST"
assert_starts 1
[[ ! -f "$STATE_DIRECTORY/failed-digest" ]]
echo 'PASS: explicit retry only approves the exact failed production digest'

for mode in pull-failure pull-interrupted; do
    reset_case
    printf '%s\n' "$MOCK_DIGEST" > "$STATE_DIRECTORY/failed-digest"
    export MOCK_MODE="$mode"
    expect_failure --retry-failed "$MOCK_DIGEST"
    [[ "$(cat "$STATE_DIRECTORY/failed-digest")" == "$MOCK_DIGEST" && ! -f "$STATE_DIRECTORY/pending-digest" ]]
    if [[ "$mode" == pull-interrupted ]]; then [[ -f "$MOCK_DIR/pull-interrupted" ]]; fi
    assert_starts 0
    export MOCK_MODE=''
    bash "$script"
    assert_starts 0
    [[ "$(cat "$STATE_DIRECTORY/failed-digest")" == "$MOCK_DIGEST" ]]
    bash "$script" --retry-failed "$MOCK_DIGEST"
    assert_starts 1
    [[ ! -f "$STATE_DIRECTORY/failed-digest" ]]
    echo "PASS: retry $mode preserves the block until a new explicit retry succeeds"
done

reset_case
printf '%s\n' "$MOCK_DIGEST" > "$STATE_DIRECTORY/failed-digest"
printf '%s\n' "$MOCK_DIGEST" > "$STATE_DIRECTORY/healthy-digest"
printf '%s\n' "$MOCK_NEW_ID" > "$MOCK_DIR/image"
bash "$script" --retry-failed "$MOCK_DIGEST"
[[ ! -f "$STATE_DIRECTORY/failed-digest" ]]
assert_starts 0
echo 'PASS: explicit retry clears a leftover block only after verifying the current image is healthy'

reset_case
printf '%s\n' "$MOCK_DIGEST" > "$STATE_DIRECTORY/failed-digest"
export MOCK_MODE=candidate-failure
expect_failure --retry-failed "$MOCK_DIGEST"
[[ "$(cat "$STATE_DIRECTORY/failed-digest")" == "$MOCK_DIGEST" ]]
[[ "$(cat "$MOCK_DIR/image")" == "$MOCK_OLD_ID" ]]
assert_starts 2
bash "$script"
assert_starts 2
echo 'PASS: a failed retry remains blocked after rollback'

reset_case
printf '%s\n' "$previous_digest" > "$STATE_DIRECTORY/failed-digest"
expect_failure --retry-failed "$previous_digest"
[[ "$(cat "$STATE_DIRECTORY/failed-digest")" == "$previous_digest" ]]
assert_starts 0
echo 'PASS: retry preserves failure record when production has changed'

for mode in registry-failure pull-failure; do
    reset_case
    export MOCK_MODE="$mode"
    expect_failure
    assert_starts 0
    [[ "$(cat "$MOCK_DIR/image")" == "$MOCK_OLD_ID" ]]
    echo "PASS: $mode preserves running container"
done

reset_case
printf '%s\n' "$MOCK_OLD_ID" > "$STATE_DIRECTORY/healthy-image"
printf '%s\n' "$previous_digest" > "$STATE_DIRECTORY/healthy-digest"
export MOCK_MODE=candidate-failure
expect_failure
assert_starts 2
[[ "$(cat "$MOCK_DIR/image")" == "$MOCK_OLD_ID" ]]
[[ "$(cat "$STATE_DIRECTORY/healthy-digest")" == "$previous_digest" ]]
[[ "$(cat "$STATE_DIRECTORY/failed-digest")" == "$MOCK_DIGEST" ]]
bash "$script"
assert_starts 2
echo 'PASS: rollback and rejected digest suppression'

reset_case
export MOCK_MODE=rollback-failure
expect_failure
[[ -f "$STATE_DIRECTORY/pending-digest" ]]
export MOCK_MODE=''
bash "$script"
[[ ! -f "$STATE_DIRECTORY/pending-digest" ]]
[[ "$(cat "$MOCK_DIR/image")" == "$MOCK_OLD_ID" ]]
echo 'PASS: interrupted rollback recovers on next run'

reset_case
printf '%s\n' "$MOCK_DIGEST" > "$STATE_DIRECTORY/pending-digest"
printf '%s\n' "$MOCK_OLD_ID" > "$STATE_DIRECTORY/rollback-image"
printf '%s\n' "$MOCK_NEW_ID" > "$MOCK_DIR/image"
bash "$script"
assert_starts 0
[[ "$(cat "$STATE_DIRECTORY/healthy-digest")" == "$MOCK_DIGEST" ]]
echo 'PASS: interrupted successful deploy is accepted'

reset_case
printf '%s\n' "$MOCK_DIGEST" > "$STATE_DIRECTORY/pending-digest"
printf '%s\n' "$MOCK_OLD_ID" > "$STATE_DIRECTORY/rollback-image"
bash "$script"
[[ "$(cat "$STATE_DIRECTORY/failed-digest")" == "$MOCK_DIGEST" ]]
[[ "$(cat "$MOCK_DIR/image")" == "$MOCK_OLD_ID" ]]
assert_starts 1
bash "$script"
assert_starts 1
echo 'PASS: interruption before candidate startup conservatively blocks the candidate after recovery'

for saved_digest in "$previous_digest" ''; do
    reset_case
    # 승인 상태 저장 후 종료되고 후보가 비정상으로 바뀐 상황을 재현한다.
    printf '%s\n' "$MOCK_DIGEST" > "$STATE_DIRECTORY/pending-digest"
    printf '%s\n' "$MOCK_OLD_ID" > "$STATE_DIRECTORY/rollback-image"
    if [[ -n "$saved_digest" ]]; then
        printf '%s\n' "$saved_digest" > "$STATE_DIRECTORY/rollback-digest"
    fi
    printf 'ghcr.io/plzslp/team-forge@%s\n' "$MOCK_DIGEST" > "$STATE_DIRECTORY/healthy-image"
    printf '%s\n' "$MOCK_DIGEST" > "$STATE_DIRECTORY/healthy-digest"
    printf '%s\n' "$MOCK_NEW_ID" > "$MOCK_DIR/image"
    printf 'running unhealthy\n' > "$MOCK_DIR/health"
    bash "$script"
    assert_starts 1
    [[ "$(cat "$MOCK_DIR/image")" == "$MOCK_OLD_ID" ]]
    if [[ -n "$saved_digest" ]]; then
        [[ "$(cat "$STATE_DIRECTORY/healthy-digest")" == "$saved_digest" ]]
    else
        [[ ! -f "$STATE_DIRECTORY/healthy-digest" ]]
    fi
    rm "$STATE_DIRECTORY/failed-digest"
    bash "$script"
    assert_starts 2
    [[ "$(cat "$MOCK_DIR/image")" == "$MOCK_NEW_ID" ]]
    [[ "$(cat "$STATE_DIRECTORY/healthy-digest")" == "$MOCK_DIGEST" ]]
    [[ ! -f "$STATE_DIRECTORY/rollback-digest" ]]
done
echo 'PASS: rollback restores or clears digest and allows retry after interrupted acceptance'

reset_case
printf 'running\n' > "$MOCK_DIR/health"
expect_failure
assert_starts 0
echo 'PASS: refuses initial deployment without a healthy baseline'

reset_case
flock "$STATE_DIRECTORY/deploy.lock" bash "$script"
assert_starts 0
echo 'PASS: concurrent run is skipped'

reset_case
printf '%s\n' "$MOCK_DIGEST" > "$STATE_DIRECTORY/failed-digest"
if flock "$STATE_DIRECTORY/deploy.lock" bash "$script" --retry-failed "$MOCK_DIGEST"; then
    echo 'Explicit retry must fail when deployment lock is held'; exit 1
fi
[[ -f "$STATE_DIRECTORY/failed-digest" ]]
assert_starts 0
echo 'PASS: explicit retry cannot approve a digest while another deployment is running'

reset_case
printf '%s\n' "$MOCK_DIGEST" > "$STATE_DIRECTORY/failed-digest"
printf '%s\n' "$MOCK_DIGEST" > "$STATE_DIRECTORY/pending-digest"
expect_failure --retry-failed "$MOCK_DIGEST"
[[ -f "$STATE_DIRECTORY/failed-digest" && ! -s "$MOCK_DIR/registry-lookups" ]]
assert_starts 0
echo 'PASS: pending recovery must finish before an explicit retry'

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
        [[ "${MOCK_MODE:-}" != registry-failure ]] || exit 1
        printf '{"digest":"%s"}\n' "$MOCK_DIGEST"
        ;;
    pull)
        [[ "${MOCK_MODE:-}" != pull-failure ]] || exit 1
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
    touch "$TEAMFORGE_DEPLOY_DIR/.env" "$TEAMFORGE_DEPLOY_DIR/docker-compose.yml" "$MOCK_DIR/starts"
    printf '%s\n' "$MOCK_OLD_ID" > "$MOCK_DIR/image"
    printf 'running healthy\n' > "$MOCK_DIR/health"
    export MOCK_MODE=''
}
expect_failure() { if bash "$script"; then echo 'Expected deployment failure'; exit 1; fi; }
assert_starts() { [[ "$(wc -l < "$MOCK_DIR/starts")" -eq "$1" ]]; }

reset_case
bash "$script"
[[ "$(cat "$STATE_DIRECTORY/healthy-digest")" == "$MOCK_DIGEST" ]]
bash "$script"
assert_starts 1
echo 'PASS: successful deploy and unchanged digest'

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

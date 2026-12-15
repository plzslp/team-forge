# VM 자동 배포

GitHub Actions가 이미지를 게시하고, OCI VM의 systemd 타이머가 새 이미지를 가져온다. 기존 Caddy와 HeatWave 설정은 유지한다. VM에 소스 코드나 GitHub Actions runner를 설치하지 않는다.

```mermaid
flowchart LR
    A[main 병합] --> B[Backend CI: Java·MySQL·배포 스크립트 검증]
    B --> C[프론트 빌드 + AMD64·ARM64 이미지 빌드]
    C --> D[GHCR: 커밋 SHA]
    D --> E[최신 main·CI 성공 확인 → production 태그]
    E --> F[VM: systemd 타이머]
    F --> G[새 digest 다운로드 → 앱 교체]
    G --> H{readiness + DB 연결}
    H -->|성공| I[배포 상태 저장]
    H -->|실패| J[이전 이미지 복구]
```

## 동작과 범위

- 부팅 약 2분 후, 이후 **이전 실행 종료 후 약 1분마다** 확인한다. 타이머 정밀도는 5초이므로 정확한 매분 실행은 아니다.
- `production` 태그의 digest를 확인하며, 변경이 없으면 컨테이너를 재시작하지 않는다. 다운로드 중에는 기존 앱을 유지한다.
- 새 앱이 240초 안에 healthy가 되지 않으면 이전 이미지를 다시 실행한다. 실패한 digest는 건너뛰고, 새 digest가 올라오면 재시도한다.
- 중복 실행은 `flock`으로 막는다. 진행 중 VM이 종료되면 다음 실행에서 미완료 배포를 확인하고 완료 또는 복구한다.
- `8081`은 **컨테이너의 loopback 전용** 관리 포트이며, 호스트나 인터넷에 공개하지 않는다. readiness는 DB 연결도 검사한다.
- 단일 앱 컨테이너를 교체하므로 **짧은 중단과 로그인 세션 초기화**가 발생한다. DB 마이그레이션은 되돌리지 않는다. 이전 앱과 호환되는 스키마 변경만 자동 배포한다.
- 배포 스크립트·Compose·systemd 파일은 자동 갱신하지 않는다. 해당 파일 변경 시 타이머를 멈추고 검토 후 수동 교체한다.

## 최초 설치

아래 명령은 **OCI VM의 Ubuntu 셸**에서 실행한다. 기존 배포 경로 `/home/ubuntu/teamforge`, 프로젝트명 `teamforge`, 서비스명 `app`을 그대로 사용한다. 다른 경로라면 `.service`의 경로도 수정한다.

### 1. 이미지 게시 확인 및 파일 다운로드

먼저 이 변경을 main에 병합하고 `Backend CI`와 `Publish deployment image` 성공을 확인한다. GHCR 패키지는 공개로 설정한다. 공개 패키지는 VM에서 토큰 없이 가져올 수 있으며, Actions에서는 기존 `GITHUB_TOKEN`을 사용한다. 별도 `GHCR_TOKEN` Secret이나 배포 SSH 키는 필요 없다.

workflow가 성공해도 최신 main이 바뀌면 `production` 승격은 생략될 수 있다. **배포할 SHA와 `production`의 digest가 일치하는 경우에만 진행한다.** 다르면 최신 운영 승격이 완료된 SHA로 다시 확인한다. digest나 복구 이미지 확인에 실패하면 셸을 종료해 배포를 중단한다. 원인을 해결한 뒤 다시 접속해 처음부터 진행한다.

```bash
set -o pipefail
sudo apt-get update
sudo apt-get install -y jq util-linux curl
docker compose version
docker buildx version

# 아래 값을 이미지가 게시된 실제 전체 커밋 SHA로 교체한다.
release_sha=REPLACE_WITH_FULL_COMMIT_SHA
image_repository=ghcr.io/plzslp/team-forge
release_digest=$(sudo docker buildx imagetools inspect "$image_repository:$release_sha" \
  --format '{{json .Manifest}}' | jq -er '.digest | select(test("^sha256:[0-9a-f]{64}$"))') || exit 1
production_digest=$(sudo docker buildx imagetools inspect "$image_repository:production" \
  --format '{{json .Manifest}}' | jq -er '.digest | select(test("^sha256:[0-9a-f]{64}$"))') || exit 1
if [[ "$release_digest" != "$production_digest" ]]; then
  printf 'SHA 이미지와 production 이미지가 다릅니다. 배포를 중단합니다.\n' >&2
  exit 1
fi
# 확인한 digest를 고정해 다운로드와 수동 배포에 사용한다.
candidate="$image_repository@$release_digest"
download_dir=$(mktemp -d)
base_url="https://raw.githubusercontent.com/plzslp/team-forge/$release_sha"
curl --fail --location "$base_url/docker-compose.yml" -o "$download_dir/docker-compose.yml"
curl --fail --location "$base_url/deploy/deploy.sh" -o "$download_dir/deploy.sh"
curl --fail --location "$base_url/deploy/teamforge-deploy.service" -o "$download_dir/teamforge-deploy.service"
curl --fail --location "$base_url/deploy/teamforge-deploy.timer" -o "$download_dir/teamforge-deploy.timer"
```

Compose V2와 Buildx가 없으면 Docker 공식 패키지의 `docker-compose-plugin`, `docker-buildx-plugin`을 설치한다.

### 2. 기존 파일 백업 및 최초 수동 배포

기존 이미지에는 새 readiness endpoint가 없으므로 **처음 한 번은 수동 배포로 healthy 기준점을 만든다**. 정상 기동을 확인하기 전에는 타이머를 활성화하지 않는다.

```bash
cd /home/ubuntu/teamforge || exit 1
sudo systemctl stop teamforge-deploy.timer 2>/dev/null || true
# 타이머를 이미 사용 중이라면 실행 중인 배포가 끝났는지 먼저 확인한다.
sudo systemctl is-active teamforge-deploy.service || true

sudo cp -a docker-compose.yml docker-compose.yml.before-auto-deploy
# 복구용 현재 이미지 ID를 별도 기록한다. 실제 컨테이너 전체 inspect는 환경변수를 출력하므로 피한다.
container_id=$(sudo docker compose ps -a -q app) || exit 1
if [[ -z "$container_id" ]]; then
  printf '복구할 기존 app 컨테이너가 없습니다. 배포를 중단합니다.\n' >&2
  exit 1
fi
previous_image=$(sudo docker inspect --format '{{.Image}}' "$container_id") || exit 1
if [[ ! "$previous_image" =~ ^sha256:[0-9a-f]{64}$ ]]; then
  printf '기존 이미지 ID를 확인할 수 없습니다. 배포를 중단합니다.\n' >&2
  exit 1
fi
printf '%s\n' "$previous_image"

sudo install -m 0644 "$download_dir/docker-compose.yml" docker-compose.yml
sudo chmod 600 .env
sudo docker pull "$candidate"
sudo env TEAMFORGE_IMAGE="$candidate" docker compose up -d --no-build --pull never --wait --wait-timeout 240 app
sudo env TEAMFORGE_IMAGE="$candidate" docker compose ps
sudo docker compose exec -T app curl --fail --silent http://127.0.0.1:8081/actuator/health/readiness
```

`.env`의 DB·공유 계정·Riot 설정은 기존 값을 유지한다. `TEAMFORGE_IMAGE`는 스크립트가 실행마다 digest로 지정하므로 자동 배포에서 `.env`의 이미지 값은 사용하지 않는다. 이후 수동 Compose 명령은 예전 이미지로 되돌릴 수 있으므로 반드시 대상 이미지를 명시한다.

최초 배포 실패 시 타이머를 켜지 말고 기존 Compose와 이미지로 복구한다.

```bash
sudo cp -a docker-compose.yml.before-auto-deploy docker-compose.yml
sudo env TEAMFORGE_IMAGE="$previous_image" docker compose up -d --no-build --pull never app
sudo docker compose logs --tail 100 app
```

### 3. 서비스 설치 및 한 번 실행

최초 배포가 healthy인 경우에만 진행한다.

```bash
sudo install -o root -g root -m 0755 "$download_dir/deploy.sh" /usr/local/sbin/teamforge-deploy
sudo install -o root -g root -m 0644 "$download_dir/teamforge-deploy.service" /etc/systemd/system/
sudo install -o root -g root -m 0644 "$download_dir/teamforge-deploy.timer" /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl start teamforge-deploy.service
sudo journalctl -u teamforge-deploy.service -n 50 --no-pager
sudo systemctl enable --now teamforge-deploy.timer
sudo systemctl list-timers teamforge-deploy.timer
```

스크립트는 root로 Docker를 조작한다. `.env`와 배포 파일을 변경할 수 있는 사용자는 VM 관리자만으로 제한한다. 비밀값은 GitHub나 이미지에 추가하지 않는다.

## 운영 명령

```bash
# 배포 이력 / 앱 로그
sudo journalctl -u teamforge-deploy.service -n 100 --no-pager
cd /home/ubuntu/teamforge || exit 1
sudo docker compose logs --tail 100 app

# 다음 확인 시각 / 지금 한 번 확인
sudo systemctl list-timers teamforge-deploy.timer
sudo systemctl start teamforge-deploy.service

# 자동 배포 중지: 실행 중인 배포는 종료까지 기다린다.
sudo systemctl disable --now teamforge-deploy.timer
sudo systemctl is-active teamforge-deploy.service || true
```

상태 파일은 `/var/lib/teamforge-deploy`에 저장된다. `healthy-image`는 복구할 이미지, `healthy-digest`는 마지막 정상 배포 digest, `failed-digest`는 재배포를 막은 digest다. `pending-digest`, `rollback-image`, `rollback-digest`는 진행 중인 배포와 복구할 이전 상태를 기록한다. 복구 시 이전 digest를 복원하며, 이전 digest를 기록하지 않은 상태라면 `healthy-digest`를 제거해 잘못된 배포 생략을 막는다.

일시적인 DB 장애 때문에 특정 이미지가 거절된 경우 원인을 해결하고 **배포가 실행 중이지 않을 때만** `sudo rm -f /var/lib/teamforge-deploy/failed-digest` 후 서비스를 다시 실행하면 같은 이미지를 재시도한다. 일반적으로는 수정 커밋을 게시해 새 digest로 배포한다.

이전 이미지는 자동 삭제하지 않는다. 수동 이미지 정리 시 `healthy-image`와 현재 컨테이너 이미지, 진행 중인 `rollback-image`는 반드시 보존한다. 복구 실패 시 앱과 DB 상태를 확인하고 타이머를 중지한 뒤 수동 복구한다.

CI 성공 시점부터 감지까지 보통 이미지 빌드 시간에 최대 약 1분이 추가된다. 이미지 다운로드와 앱 기동 시간은 별도다. GitHub runner 대기나 네트워크 장애가 있으면 더 길어질 수 있다.

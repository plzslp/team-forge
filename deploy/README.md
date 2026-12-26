# VM 자동 배포

GitHub Actions가 검증한 이미지를 GHCR에 게시하고, OCI VM이 새 이미지를 주기적으로 가져온다. 기존 Caddy와 HeatWave 설정은 유지한다.

로그인 요청 제한을 처음 배포하기 전에는 [프록시 신뢰 설정](LOGIN_RATE_LIMIT.md)을 먼저 적용한다. 앱 이미지만 갱신하면 VM의 Compose와 환경 변수는 바뀌지 않는다.

빌드 작업은 읽기 권한으로 실행하며 압축 이미지 파일을 아티팩트로 전달한다. 별도 runner의 게시 작업만 GHCR 쓰기 권한을 가진다. 아티팩트는 1일간 보관하며 게시 작업에서는 이미지를 실행하거나 의존성 코드를 빌드하지 않는다.

현재 자동 배포는 main 소스와 빌드에 사용한 의존성을 신뢰한다. 아티팩트 digest 검사는 전달 파일의 무결성을 확인하며, readiness는 실행 후 앱·DB 상태를 확인한다. 두 검사는 악성 의존성이나 이미지 내용의 안전성을 독립적으로 승인하는 절차가 아니다. 빌드 공급망이 변조되면 정상 게시 경로를 통해 운영 앱과 앱에 주입되는 자격 증명에 영향을 줄 수 있다. 독립적인 이미지 내용 승인·수동 승격 절차는 현재 도입하지 않은 별도 보안 정책이다.

| 파일 | 역할 |
| --- | --- |
| `install.sh` | 최초 설치·이미지 검증·백업·수동 복구 |
| `deploy.sh` | 새 이미지 확인·컨테이너 교체·기동 확인·실패 시 롤백 |
| `teamforge-deploy.service`, `.timer` | VM 부팅 후 자동 배포 실행 및 주기 설정 |

```mermaid
flowchart LR
    A[main 병합] --> B[CI 성공]
    B --> C[프론트·이미지 빌드]
    C --> D[GHCR production 승격]
    D --> E[VM 타이머]
    E --> F[이미지 다운로드·앱 교체]
    F --> G{앱·DB 정상}
    G -->|성공| H[배포 상태 저장]
    G -->|실패| I[이전 이미지 복구]
```

## 최초 설치

아래 명령은 **OCI VM의 Ubuntu 셸**에서 실행한다. 설치 대상은 이미 앱이 실행 중인 `/home/ubuntu/teamforge`이며, 기존 `.env`와 `docker-compose.yml`이 필요하다. Docker, Compose V2, Buildx가 설치되어 있어야 한다. 설치 경로는 `install.sh`와 `.service`에 고정되어 있다.

먼저 이 변경을 main에 병합하고 `Backend CI`와 `Publish deployment image` 성공을 확인한다. GHCR 패키지는 공개로 설정한다. VM은 토큰 없이 이미지를 가져오며 Actions는 기존 `GITHUB_TOKEN`을 사용한다.

```bash
sudo apt-get update
sudo apt-get install -y jq util-linux curl
docker compose version
docker buildx version

# 운영 이미지가 게시된 실제 전체 커밋 SHA 40자로 교체한다.
release_sha=REPLACE_WITH_FULL_COMMIT_SHA
curl --fail --location \
  "https://raw.githubusercontent.com/plzslp/team-forge/$release_sha/deploy/install.sh" \
  --output "$HOME/teamforge-install.sh" || exit 1
sudo bash "$HOME/teamforge-install.sh" "$release_sha"
```

설치 스크립트는 다음 순서로 실행한다.

1. SHA 이미지와 `production`의 digest가 일치하는지, 기존 앱의 복구 이미지가 로컬에 있는지 확인한다.
2. 같은 커밋의 Compose·배포 스크립트·systemd 파일을 내려받고 후보 이미지를 다운로드한다.
3. 기존 Compose·이미지 ID·배포 상태를 임시 디렉터리에 완성한 뒤 `install-backup`으로 이동하고 새 앱을 실행한다. 백업 준비 중 중단돼 남은 `.install-backup.*`는 정식 백업으로 취급하지 않아 재설치를 막지 않는다. 기동 실패 시 기존 Compose와 이미지로 복구한다.
4. 실제 실행 이미지와 readiness를 확인한 뒤 선택한 digest를 정상 배포 기준으로 기록하고 타이머를 활성화한다. 설치 중에는 `production`을 다시 조회해 다른 이미지를 배포하지 않는다. 이후 정기 실행부터 새 `production`을 확인한다.

검증이나 다운로드가 실패하면 앱을 교체하지 않는다. 파일 등록·상태 인계가 실패하면 자동화를 일시 정지하며, 타이머 활성화 실패 시에도 다시 비활성화한다. 오류 발생 시 출력된 원인과 앱 로그를 확인한다.

`.env`는 VM의 기존 파일을 사용하며 내용을 출력하거나 GitHub로 전송하지 않는다. 설치는 root로 실행한다. `.env`와 배포 파일을 수정할 권한은 VM 관리자에게만 부여한다.

설치 스크립트는 최초 설정용이다. 설치와 수동 복구는 전용 잠금으로 동시에 실행되지 않으며, 다른 설치·복구가 진행 중이면 타이머를 변경하기 전에 중단한다. 기존 타이머·배포가 실행 중이어도 중단하며, `install-backup`을 덮어쓰지 않는다.

**설치를 재시도할 때는 먼저 아래 `rollback` 명령으로 최초 앱을 복구하고, 로그와 웹 접속으로 정상 동작을 확인한다. 그다음 기존 `install-backup`을 다른 이름으로 보관한 뒤 설치를 다시 실행한다.** 실패한 후보가 실행 중인 채 백업만 옮기고 재설치하면 그 후보가 새로운 복구 기준이 되므로 이 순서를 지킨다. 백업에 기록된 이미지는 삭제하지 않는다.

## 결과 확인과 수동 복구

```bash
sudo systemctl list-timers teamforge-deploy.timer
sudo journalctl -u teamforge-deploy.service -n 50 --no-pager
cd /home/ubuntu/teamforge || exit 1
sudo docker compose ps
sudo docker compose logs --tail 100 app
```

최초 설치 전 앱으로 되돌리려면 다음 명령을 실행한다. SSH 재접속 후에도 사용할 수 있도록 백업은 VM에 저장된다.

```bash
sudo bash "$HOME/teamforge-install.sh" rollback
```

복구 명령은 타이머를 비활성화하고 `install-backup`의 Compose·이미지를 사용한다. 실행 중인 배포가 있으면 완료 후 다시 실행해야 한다. 복구할 이미지가 없으면 앱 변경 전에 중단한다. 복구 후 앱 로그와 웹 접속을 확인한다. DB 마이그레이션은 되돌리지 않는다.

수동 복구 전의 자동 배포 상태는 `install-backup/rollback-state.*`에 보관하고 무효화한다. `manual-mode`가 있는 동안 자동 배포 서비스는 실행 앱을 변경하지 않는다. **수동 복구 후에는 타이머만 켜서 재개하지 말고, 위 재설치 절차로 정상 배포 기준을 다시 설정한다.** 설치 전 상태도 `install-backup/deployment-state`에 보관된다.

정상 동작이 확인된 과거 릴리스라도 현재 `production`과 digest가 다르면 재설치를 거절한다. 이는 현재 운영 승격 대상만 설치하도록 한 정책이다. 현재 production이 이 VM에서 정상 기동하지 못한다면 호환되는 이미지가 production으로 승격될 때까지 복구한 앱을 수동 모드로 운영한다. 과거 버전을 기준으로 production과 독립적으로 자동화를 재개하는 기능은 제공하지 않는다.

## 운영

- VM 부팅 약 2분 후, 이후 **이전 실행 종료 후 약 1분마다** 새 digest를 확인한다. 다운로드 중에는 기존 앱을 유지한다.
- 새 앱이 240초 안에 healthy가 되지 않으면 이전 이미지로 롤백한다. 롤백이 성공하면 실패한 digest는 건너뛰고 새 digest가 게시될 때 다시 배포한다. 롤백도 실패하면 새 이미지 확인보다 복구를 우선한다.
- `pending-digest` 기록 후 실제 앱 교체 전에 중단된 경우에도, 다음 실행에서 기존 앱을 복구하고 후보를 실패 이미지로 차단한다. 기동 실패와 준비 중 중단을 구분하지 않고 기존 앱 보존을 우선하는 정책이며, 같은 후보를 다시 적용하려면 아래 명시적 재시도 절차를 사용한다.
- `8081`은 컨테이너 loopback 전용 관리 포트다. 외부에는 노출하지 않으며 readiness에 DB 연결 검사를 포함한다.
- 단일 앱 컨테이너를 교체하므로 짧은 접속 중단과 로그인 세션 초기화가 발생한다. 이전 앱과 호환되는 DB 스키마 변경만 자동 배포한다.
- Compose·스크립트·systemd 파일은 자동 갱신하지 않는다. 해당 파일 변경 시 타이머를 멈추고 검토 후 교체한다.
- 수동 Compose 변경 명령에는 대상 `TEAMFORGE_IMAGE`를 명시한다. `.env`의 예전 이미지 값으로 앱이 되돌아갈 수 있다.
- 운영 승격은 CI 성공과 **조회 시점의 최신 main**을 확인한다. main 조회와 GHCR 태그 변경은 하나의 원자적 작업이 아니므로 그 사이 main이 갱신되면 직전의 CI 검증 이미지가 먼저 배포될 수 있다. 이후 정상 승격된 이미지로 갱신한다.

```bash
# 새 이미지 확인을 지금 실행
sudo systemctl start teamforge-deploy.service

# 자동 배포 중지: 이미 실행 중인 배포는 종료까지 기다린다.
sudo systemctl disable --now teamforge-deploy.timer
sudo systemctl is-active teamforge-deploy.service || true
```

자동 배포 상태는 `/var/lib/teamforge-deploy`에 저장된다. `healthy-image`·`healthy-digest`는 정상 배포, `failed-digest`는 재시도를 막은 이미지, `pending-digest`·`rollback-image`·`rollback-digest`는 진행 중인 배포와 복구 상태다. `manual-mode`는 설치 미완료 또는 수동 복구에 따른 자동화 일시 정지 상태다. 최초 설치 백업인 `/home/ubuntu/teamforge/install-backup`과 구분한다.

### 자동 롤백 실패

롤백까지 실패하면 복구 대기 상태가 유지되므로 **새 이미지를 게시하는 것만으로는 배포가 재개되지 않는다.** 타이머를 중지하고 배포·컨테이너 로그와 DB 연결을 확인한다. DB 및 앱 오류를 해결해 이전 앱의 readiness를 회복할 수 있게 한 뒤, 서비스를 수동 실행해 복구 처리가 성공하는지 확인한다. 복구용 상태 파일을 임의로 삭제하지 않는다.

```bash
sudo systemctl disable --now teamforge-deploy.timer
sudo journalctl -u teamforge-deploy.service -n 100 --no-pager
cd /home/ubuntu/teamforge || exit 1
sudo docker compose ps -a
sudo docker compose logs --tail 100 app

# DB·앱 오류 해결 후 실행한다. 복구 처리가 성공한 경우에만 타이머를 재개한다.
sudo systemctl start teamforge-deploy.service && sudo systemctl enable --now teamforge-deploy.timer
sudo systemctl is-active teamforge-deploy.timer
```

앱 복구 후에도 같은 서비스 실행에서 GHCR 조회가 실패하면 타이머는 꺼진 상태로 남는다. 로그에서 실패 지점을 확인하고 네트워크·레지스트리 문제가 해결된 뒤 위 서비스 실행·타이머 활성화 명령을 다시 실행한다. 마지막 `is-active` 결과가 `active`인지 확인한다. 이는 정기 배포의 복구 절차이며, `manual-mode`가 남은 수동 복구는 재설치로 처리한다.

### 실패 이미지 재시도

일시적 장애를 해결한 뒤 같은 이미지를 재시도하려면 먼저 타이머를 끄고 진행 중인 배포가 끝났는지 확인한다.

```bash
sudo systemctl disable --now teamforge-deploy.timer
sudo systemctl is-active teamforge-deploy.service || true
```

서비스가 `inactive` 또는 `failed`일 때 실패 digest를 다시 확인한다. 실행 중이면 종료까지 기다린다. 복구 대기 상태가 있으면 위 자동 롤백 실패 절차를 먼저 완료한다.

```bash
sudo cat /var/lib/teamforge-deploy/failed-digest
# 확인한 실제 digest로 교체한다. 실패 기록과 production이 모두 일치할 때만 재시도한다.
sudo /usr/local/sbin/teamforge-deploy --retry-failed sha256:REPLACE_WITH_64_HEX_DIGEST \
  && sudo systemctl enable --now teamforge-deploy.timer
sudo systemctl is-active teamforge-deploy.timer
```

재시도 명령은 배포 잠금 안에서 digest를 비교하므로 실패 기록이 바뀌면 중단한다. **실패 기록을 유지한 채 승인된 이번 실행에서만 차단을 우회하며, 정상 배포가 확인된 뒤 기록을 제거한다.** 다운로드 실패·중단으로 pending이 기록되지 않았다면 같은 명령을 다시 실행할 수 있다. 그 사이 타이머를 켜도 같은 실패 이미지는 새 승인 없이 배포하지 않는다. pending이 남았다면 자동 롤백 실패 절차로 복구 처리를 먼저 완료한다.

상태 파일을 직접 삭제하지 않는다. 일반적으로는 수정 커밋으로 새 digest를 게시한다. 이전 이미지는 자동 삭제하지 않으며, 현재 이미지와 복구용 이미지는 수동 정리 시에도 보존한다.

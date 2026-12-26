# 로그인 요청 제한 운영 설정

현재 구성인 인터넷 → 호스트 Caddy → loopback 공개 포트 → Spring 컨테이너를 기준으로 한다. 프록시·로드밸런서를 추가하면 신뢰 경로를 다시 검토한다.

## 제한 정책

| 항목 | 기본 동작 |
| --- | --- |
| 대상 | 모든 `POST /login` 요청 |
| 한도 | 성공·실패에 관계없이 IP별 최근 1분에 10회 |
| 응답 | `429`, `LOGIN_RATE_LIMITED`, 초 단위 `Retry-After`, `Cache-Control: no-store` |
| 성공·CSRF 거절 | 모두 요청 수에 포함. 허용된 요청의 기존 CSRF 검증은 유지 |
| 기존 세션 | API 호출·로그아웃·정적 화면에 이 제한을 적용하지 않음 |
| IP 구분 | 직접 연결 주소가 신뢰 목록에 있을 때만 X-Forwarded-For를 오른쪽부터 해석 |
| 저장 | 단일 JVM 메모리. 재시작 시 초기화, 여러 앱 인스턴스 간 공유 안 함 |
| 메모리 상한 | 최대 10,000개 주소. 상한 도달 시 만료 이력을 정리하고, 모두 사용 중이면 새 주소를 잠시 거절 |

여러 사용자가 같은 외부 IP를 사용하면 요청 한도도 공유한다. 제한된 요청은 대기 시간을 연장하지 않는다. 여러 IP에서 분산된 시도나 다른 경로의 서비스 거부 공격까지 막는 기능은 아니다.

## 신뢰할 프록시 주소

`TEAMFORGE_AUTH_TRUSTED_PROXIES`에는 **Spring이 직접 연결 주소로 보는 프록시의 IP/CIDR**을 지정한다. 기본값은 `127.0.0.1/32,::1/128`이며, 전체 사설 대역을 자동 신뢰하지 않는다. Spring의 전역 forwarded-header 처리는 `none`으로 유지하고 이 판별과 중복 적용하지 않는다.

호스트 Caddy가 Docker의 loopback 포트에 연결하는 일반적인 bridge 구성에서는 컨테이너의 네트워크 게이트웨이가 직접 연결 주소로 나타날 수 있다. VM의 Ubuntu 셸에서 네트워크 이름과 게이트웨이 후보를 확인한다. 이 명령은 환경 변수나 비밀번호를 출력하지 않는다.

```bash
cd /home/ubuntu/teamforge || exit 1
container_id=$(sudo docker compose ps -q app)
sudo docker inspect --format '{{range $name, $network := .NetworkSettings.Networks}}{{$name}}: {{$network.Gateway}}{{println}}{{end}}' "$container_id"
```

실제 프록시 연결 주소와 일치하는 게이트웨이만 `/32`로 등록한다. IPv6 주소는 `/128`로 제한한다. 예를 들어 직접 연결 주소가 `172.18.0.1`인 경우 VM `.env`에 다음 **비밀값이 아닌 설정**을 추가한다. 이 주소를 확인 없이 그대로 사용하지 않는다.

```properties
TEAMFORGE_AUTH_TRUSTED_PROXIES=127.0.0.1/32,::1/128,172.18.0.1/32
```

프록시를 신뢰 목록에 넣지 않으면 외부 헤더는 무시하고 직접 연결 IP로 제한한다. 보안 검사를 생략하지는 않지만, Caddy 뒤의 여러 사용자가 하나의 제한을 공유할 수 있으므로 운영 반영 전에 설정한다. Docker 네트워크를 다시 만들면 주소가 달라질 수 있다.

Caddy `reverse_proxy`의 기본 X-Forwarded-For 처리와 기존 loopback 포트 공개 설정을 유지한다. 임의 클라이언트가 넣은 헤더를 무조건 통과시키거나 `0.0.0.0/0`을 신뢰 목록에 넣지 않는다. IP 헤더가 실제 연결에서 구분되는지는 아래 외부 IP별 점검으로 확인한다. [Caddy 헤더 처리](https://caddyserver.com/docs/caddyfile/directives/reverse_proxy#headers)

## 기존 VM에 처음 적용

1. **main 승격 전** 자동 배포 타이머를 끄고 실행 중인 배포가 종료됐는지 확인한다. 실행 중이면 끝날 때까지 기다린다.
2. VM `.env`에 확인한 프록시 주소를 추가한다. 비밀번호·Riot 키 등 나머지 값은 유지한다.
3. 이번 변경의 커밋에서 새 `docker-compose.yml`을 내려받아 검토 후 VM 파일에 반영한다. 이미지와 같은 릴리스의 파일을 사용하고, 변경 전 파일은 백업한다. 이 파일은 자동 갱신되지 않는다.
4. 해당 main의 CI·이미지 게시·production 승격 성공 후, 서비스를 수동 실행해 앱 기동을 확인하고 타이머를 재개한다. 서비스가 실패하면 먼저 로그와 기존 복구 절차를 확인한다.

```bash
sudo systemctl disable --now teamforge-deploy.timer
sudo systemctl is-active teamforge-deploy.service || true

# 위 2~3단계와 이미지 승격이 완료된 뒤 실행한다.
sudo systemctl start teamforge-deploy.service && sudo systemctl enable --now teamforge-deploy.timer
sudo systemctl is-active teamforge-deploy.timer
sudo journalctl -u teamforge-deploy.service -n 50 --no-pager
```

단순히 `.env`만 바꾸거나 컨테이너를 `restart`하는 것으로는 주입된 환경 변수가 바뀌지 않는다. 새 Compose와 함께 자동 배포의 컨테이너 교체를 거쳐야 한다. 수동 `compose up`을 사용할 때는 [배포 문서](README.md)의 이미지 지정·복구 정책을 따른다.

## 적용 후 확인

- 자신의 IP에서 로그인 요청 10회 후 11번째 요청이 `429`이고 `Retry-After`가 있는지 확인한다. 성공한 요청도 포함되며, 각 요청이 1분을 지나면 해당 횟수만 만료된다.
- 같은 공유 계정으로도 **다른 외부 IP**에서는 로그인할 수 있는지 확인한다. 같은 Wi-Fi의 두 기기는 동일 IP일 수 있다.
- 브라우저에서 대기 시간이 안내되고, 만료 후 로그인 버튼이 다시 활성화되는지 확인한다.
- 이미 로그인한 브라우저의 참가자·경기 조회가 계속 동작하는지 확인한다.
- 비밀번호나 API 키를 로그·스크린샷·이슈에 남기지 않는다.

기본 한도는 `teamforge.auth.rate-limit.max-requests`, `window`, `max-clients` 설정으로 조정한다. 사용자별 OAuth나 다중 인스턴스를 도입할 때는 별도 정책과 공유 저장소를 검토한다.

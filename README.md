# yarde

YARDE — Your Agent-driven Runtime Dev Environment.

로컬 개발에 필요한 인프라(DB, 캐시, 메시지 큐, 검색, 오브젝트 스토리지, 클라우드 에뮬레이터 등)를 컨테이너로 관리하는 CLI. 
Claude Code와 Codex에서 스킬로 대화하며 서비스를 추가·기동하고, 현황은 Chrome 확장으로  사이드 패널에서 확인 가능.

- 서비스는 카탈로그 템플릿으로 추가하거나(`yarde add`), 임의의 이미지를 서비스로 정의한다(`yarde new`).
- 포트는 `127.0.0.1`에만 게시한다.
- 비밀번호는 `yarde add`/`yarde new`가 장비에서 생성하고  `~/.yarde/services/<name>/service.env`(0600)에만 저장. 

현재 지원하는 런타임 :  Apple Container(macOS) 
런타임 호출 :  `lib/runtime_apple.sh` 

## 설치

요구 사항: macOS, [Apple Container](https://github.com/apple/container), bash, python3.

```sh
git clone <this repo> && cd yarde
bin/yarde setup            # ~/.yarde 생성, ~/.local/bin/yarde 심링크
yarde init                 # container system 시작, 네트워크 생성
yarde skill install        # Claude Code, Codex 스킬 설치 (--claude / --codex 로 한쪽만)
yarde extension install    # Chrome native messaging host 등록 (선택)
```

Chrome 확장 setup :  `chrome://extensions` → 개발자 모드 → "압축해제된 확장 프로그램을 로드합니다" → 이 저장소의 `extension/` 디렉터리를 선택.

## 스킬로 시작하기 (Claude Code, Codex)

`yarde skill install`은 이 저장소의 `skill/`을 아래 두 경로에 심링크한다. 설치 후 **새 세션**을 열어야 스킬이 인식된다.

| 에이전트 | 설치 경로 | 스킬을 지정해 부르는 방법 |
|---|---|---|
| Claude Code | `~/.claude/skills/yarde` | `/yarde <요청>` |
| Codex | `~/.codex/skills/yarde` (`CODEX_HOME`이 있으면 그 아래) | `$yarde <요청>` |

스킬 이름을 붙이지 않고 평소처럼 말해도 된다. 요청이 로컬 DB·큐·검색·에뮬레이터에 관한 것이면 에이전트가 yarde 스킬을 골라 쓴다.

```text
이 프로젝트에 postgres랑 redis가 필요해. 띄워 줘.
/yarde opensearch 하나 추가해 줘. 포트는 비어 있는 걸로.
$yarde 지금 떠 있는 서비스 상태 알려 줘.
/yarde mongodb 접속 정보 알려 줘.
```

에이전트는 다음 순서로 진행한다.

1. `yarde status`로 현재 상태를 확인하고, container system이 꺼져 있으면 `yarde init`을 실행한다.
2. 카탈로그에 템플릿이 있으면 `yarde add`, 없으면 이미지 문서를 보고 `yarde new`로 서비스를 정의한다.
3. `yarde lint`와 `yarde up --dry-run`으로 이미지와 포트를 보여 준 뒤 `yarde up`으로 기동한다.
4. `yarde info`로 엔드포인트와 env 파일 경로를 알려 준다. 비밀번호 값은 출력하지 않는다.
5. `yarde register`로 프로젝트가 쓰는 서비스를 기록한다. 이후에는 `yarde up-for <project>` 한 번으로 올린다.

에이전트는 `yarde reset`(데이터 볼륨 삭제)과 `yarde remove`를 사용자가 명시적으로 요청할 때만 실행한다.

설치 상태 확인과 제거:

```sh
yarde skill status
yarde skill install --codex --copy   # 심링크 대신 복사본으로 설치 (스킬을 고치면 다시 실행)
yarde skill uninstall                # yarde가 만든 링크·복사본만 제거
```

프로젝트 저장소의 `CLAUDE.md`나 `AGENTS.md`에 넣을 안내 문구는 `docs/AGENT_CONTRACT.md`에 있다.

## CLI로 직접 사용

```sh
yarde catalog                               # 제공 템플릿
yarde add postgres                          # 템플릿으로 서비스 생성 (비밀번호 자동 생성)
yarde add pg-reports --from postgres --port auto:5432   # 같은 템플릿의 두 번째 인스턴스, 빈 포트 자동 선택
yarde up postgres                           # 기동, health 대기
yarde info postgres                         # 엔드포인트, 접속 방법, env 파일 경로 (비밀번호는 가려짐)
yarde status                                # 전체 상태
```

카탈로그에 없는 이미지는 `yarde new`로 정의한다.

```sh
yarde new minio --image quay.io/minio/minio:<tag> \
    --port auto:9000 --port auto:9001 --volume data:/data \
    --env MINIO_ROOT_USER=admin --secret MINIO_ROOT_PASSWORD \
    --args "server /data/store --console-address :9001" \
    --health 'curl -sf http://127.0.0.1:9000/minio/health/live' \
    --connect 'http://127.0.0.1:9001'
yarde lint minio && yarde up --dry-run minio && yarde up minio
```

프로젝트가 쓰는 서비스를 등록해 두면 한 번에 올릴 수 있다.

```sh
yarde register myapp --services "postgres redis" --dir "$PWD"
yarde up-for myapp
```

전체 명령은 `yarde --help`.

## 데이터 위치

| 경로 | 내용 |
|---|---|
| `~/.yarde/services/<name>/service.conf` | 서비스 정의 (이미지, 포트, 볼륨, health, 접속 방법) |
| `~/.yarde/services/<name>/service.env` | 컨테이너 환경변수와 생성된 비밀번호 (0600) |
| `~/.yarde/projects/<project>.conf` | 프로젝트가 쓰는 서비스 목록 |
| `~/.yarde/trash/` | `yarde remove`로 치운 정의, lint에 실패해 추가되지 않은 정의 |

`YARDE_HOME`으로 위치를 바꿀 수 있다. 데이터 볼륨은 런타임이 관리하며 이름은 `yarde-<service>-<role>`이다.

## service.conf

`KEY="값"`, `KEY='값'`, `KEY=<정수>` 형식의 줄만 허용한다. 큰따옴표 안에서는 `$SERVICE_DIR/`만 확장된다. conf는 bash로 source 되므로, yarde는 source 전에 이 문법을 검사하고 어긋나면 로드하지 않는다.

| KEY | 의미 |
|---|---|
| `IMAGE` | 이미지 (태그 고정 필수) |
| `PORTS` | `HOST:CONTAINER` 목록. `BIND_ADDR`(기본 `127.0.0.1`)에 게시 |
| `DATA_VOLUMES` | `yarde-<service>-<role>:/path` 목록 |
| `BIND_MOUNTS` | `$SERVICE_DIR/<dir>:/target[:ro]` 목록. 디렉터리만 가능 |
| `MEMORY`, `CPUS`, `ARGS`, `ENTRYPOINT`, `RUN_AS`(`UID:GID`) | 실행 옵션 |
| `EXTRA_FLAGS` | `--ulimit`, `--workdir`, `--read-only`, `--platform`, `--arch`, `--shm-size`, `--init`만 허용 |
| `HEALTH_CMD`, `HEALTH_TIMEOUT` | 컨테이너 안에서 실행하는 health 명령. 비밀번호 인자 금지 |
| `DEPENDS_ON` | 먼저 올릴 서비스 |
| `CONNECT` | 호스트에서 접속하는 방법 `'a; b'`. 비밀번호 금지 |
| `SEC_WARN` | 알려진 로컬 개발용 약점 `'check: 설명; ...'`. `yarde security`가 warn으로 보고 |
| `DISABLED` | 값이 있으면 `up`에서 건너뜀 |

`yarde lint`가 FAIL을 내는 서비스는 `yarde up`이 시작하지 않는다.

## 다른 컨테이너 도구와 함께 쓰기

yarde는 이름이 `yarde-`로 시작하는 컨테이너와 볼륨, `yardenet` 네트워크만 다룬다. 다른 도구가 같은 호스트 포트를 쓰고 있으면 `yarde up`은 컨테이너를 만들지 않고 어느 프로세스가 포트를 잡고 있는지 알려 준다. 이 경우 `--port auto:<port>`로 다른 포트에 서비스를 만든다.

## 주의

- 재부팅 후 자동 시작하지 않는다. `yarde recover`를 실행한다.
- `yarde reset <svc>`는 데이터 볼륨을 삭제한다. 복구 수단이 없다.
- `yarde up`은 기존 컨테이너를 재사용한다. `service.conf`를 고쳤으면 `yarde restart <svc>`.

## 테스트

```sh
tests/run.sh    # 컨테이너 없이 스텁으로 실행. 실제 ~/.yarde는 건드리지 않는다
```

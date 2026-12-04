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

Apple Container는 공식 `.pkg`(`/usr/local/bin/container`)와 Homebrew(`/opt/homebrew/bin/container`) 설치를 모두 인식한다. 다른 경로에 설치했다면 `CONTAINER_BIN`에 절대 경로를 지정한다. Chrome 확장을 쓴다면 `CONTAINER_BIN`을 지정한 상태로 `yarde extension install`을 실행해야 확장에도 반영된다.

```sh
git clone https://github.com/euzin/yarde.git && cd yarde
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
| `DATA_VOLUMES` | `yarde-<service>-<role>:/path` 목록. 다른 서비스의 볼륨 이름은 lint FAIL |
| `BIND_MOUNTS` | `$SERVICE_DIR/<dir>:/target[:ro]` 목록. 디렉터리만 가능. `,`가 들어간 항목과 서비스 디렉터리 밖을 가리키는 심링크는 lint FAIL |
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

## 보안

yarde는 개발자 한 명이 쓰는 로컬 개발 장비용이다. 운영 데이터나 실제 자격증명을 넣는 용도가 아니다.

- 카탈로그의 Redis, Kafka, OpenSearch, LocalStack, Prometheus 템플릿은 인증 없이 뜬다. `127.0.0.1` 게시는 외부 네트워크의 접근만 막는다. 같은 장비의 다른 프로세스·계정과, 브라우저로 방문한 웹페이지가 보내는 요청은 이 포트에 닿는다.
- 모든 서비스는 `yardenet` 네트워크 하나를 같이 쓴다. `yarde new`에는 출처를 아는 이미지만 쓴다.
- `yarde security`는 설정, env 파일 권한, 실제 리스너 주소를 점검한다. FAIL이 있으면 exit 1.
- 런타임의 inspect 명령은 컨테이너 env를 평문으로 출력한다. 그 출력을 공유하지 않는다.
- `yarde remove`는 정의를 `service.env`와 함께 `~/.yarde/trash/`로 옮기고 지우지 않는다. 필요 없어지면 직접 지운다.

취약점은 공개 이슈로 올리지 말고 GitHub 저장소 Security 탭의 "Report a vulnerability"로 알려 주기 바란다.

## 라이선스

MIT. [LICENSE](LICENSE) 참고.

---

# yarde (English)

YARDE — Your Agent-driven Runtime Dev Environment.

A CLI that manages the infrastructure local development needs (databases, caches, message queues, search, object storage, cloud emulators and so on) as containers.
In Claude Code and Codex you add and start services by talking to a skill, and you can check the current state in a Chrome extension side panel.

- Services are added from a catalog template (`yarde add`), or any image can be defined as a service (`yarde new`).
- Ports are published on `127.0.0.1` only.
- Passwords are generated on the machine by `yarde add`/`yarde new` and stored only in `~/.yarde/services/<name>/service.env` (0600).

Supported runtime: Apple Container (macOS)
Runtime calls: `lib/runtime_apple.sh`

## Install

Requirements: macOS, [Apple Container](https://github.com/apple/container), bash, python3.

Apple Container is found whether it was installed from the official `.pkg` (`/usr/local/bin/container`) or with Homebrew (`/opt/homebrew/bin/container`). For any other location, set `CONTAINER_BIN` to the absolute path. If you use the Chrome extension, run `yarde extension install` with `CONTAINER_BIN` set so the extension uses it too.

```sh
git clone https://github.com/euzin/yarde.git && cd yarde
bin/yarde setup            # create ~/.yarde and the ~/.local/bin/yarde symlink
yarde init                 # start the container system, create the network
yarde skill install        # install the Claude Code and Codex skill (--claude / --codex for one only)
yarde extension install    # register the Chrome native messaging host (optional)
```

Chrome extension setup: `chrome://extensions` → Developer mode → "Load unpacked" → select this repository's `extension/` directory.

## Getting started with the skill (Claude Code, Codex)

`yarde skill install` symlinks this repository's `skill/` to the two paths below. Open a **new session** after installing so the skill is picked up.

| Agent | Install path | How to call the skill by name |
|---|---|---|
| Claude Code | `~/.claude/skills/yarde` | `/yarde <request>` |
| Codex | `~/.codex/skills/yarde` (under `CODEX_HOME` if it is set) | `$yarde <request>` |

You can also just ask in plain language without the skill name. When the request is about a local database, queue, search engine or emulator, the agent picks the yarde skill.

```text
This project needs postgres and redis. Start them.
/yarde add an opensearch instance on any free port.
$yarde show me the status of the running services.
/yarde how do I connect to mongodb?
```

The agent proceeds in this order.

1. It checks the current state with `yarde status`, and runs `yarde init` if the container system is down.
2. If the catalog has a template it uses `yarde add`; otherwise it reads the image's documentation and defines the service with `yarde new`.
3. It shows the image and ports with `yarde lint` and `yarde up --dry-run`, then starts the service with `yarde up`.
4. It reports the endpoint and the env file path with `yarde info`. Password values are not printed.
5. It records which services the project uses with `yarde register`. After that, a single `yarde up-for <project>` starts them all.

The agent runs `yarde reset` (deletes data volumes) and `yarde remove` only when the user explicitly asks for it.

Checking and removing the installation:

```sh
yarde skill status
yarde skill install --codex --copy   # install a copy instead of a symlink (run again after editing the skill)
yarde skill uninstall                # removes only the links and copies yarde created
```

The snippet to put in a project repository's `CLAUDE.md` or `AGENTS.md` is in `docs/AGENT_CONTRACT.md`.

## Using the CLI directly

```sh
yarde catalog                               # templates that ship with yarde
yarde add postgres                          # create a service from a template (password generated automatically)
yarde add pg-reports --from postgres --port auto:5432   # a second instance of the same template on a free port
yarde up postgres                           # start and wait for health
yarde info postgres                         # endpoint, connect hints, env file path (passwords masked)
yarde status                                # state of every service
```

An image that is not in the catalog is defined with `yarde new`.

```sh
yarde new minio --image quay.io/minio/minio:<tag> \
    --port auto:9000 --port auto:9001 --volume data:/data \
    --env MINIO_ROOT_USER=admin --secret MINIO_ROOT_PASSWORD \
    --args "server /data/store --console-address :9001" \
    --health 'curl -sf http://127.0.0.1:9000/minio/health/live' \
    --connect 'http://127.0.0.1:9001'
yarde lint minio && yarde up --dry-run minio && yarde up minio
```

Register the services a project uses and you can start them in one command.

```sh
yarde register myapp --services "postgres redis" --dir "$PWD"
yarde up-for myapp
```

For every command see `yarde --help`.

## Where data lives

| Path | Contents |
|---|---|
| `~/.yarde/services/<name>/service.conf` | Service definition (image, ports, volumes, health, connect hints) |
| `~/.yarde/services/<name>/service.env` | Container environment variables and generated passwords (0600) |
| `~/.yarde/projects/<project>.conf` | The services a project uses |
| `~/.yarde/trash/` | Definitions moved away by `yarde remove`, and definitions that failed lint and were not added |

Set `YARDE_HOME` to change the location. Data volumes are managed by the runtime and are named `yarde-<service>-<role>`.

## service.conf

Only lines of the form `KEY="value"`, `KEY='value'` or `KEY=<integer>` are allowed. Inside double quotes only `$SERVICE_DIR/` is expanded. A conf is sourced as bash, so yarde checks this grammar before sourcing and does not load a file that breaks it.

| KEY | Meaning |
|---|---|
| `IMAGE` | Image (a pinned tag is required) |
| `PORTS` | List of `HOST:CONTAINER`. Published on `BIND_ADDR` (default `127.0.0.1`) |
| `DATA_VOLUMES` | List of `yarde-<service>-<role>:/path`. Another service's volume name is a lint FAIL |
| `BIND_MOUNTS` | List of `$SERVICE_DIR/<dir>:/target[:ro]`. Directories only. An entry containing `,` or a symlink that leaves the service directory is a lint FAIL |
| `MEMORY`, `CPUS`, `ARGS`, `ENTRYPOINT`, `RUN_AS` (`UID:GID`) | Run options |
| `EXTRA_FLAGS` | Only `--ulimit`, `--workdir`, `--read-only`, `--platform`, `--arch`, `--shm-size`, `--init` are allowed |
| `HEALTH_CMD`, `HEALTH_TIMEOUT` | Health command run inside the container. No password arguments |
| `DEPENDS_ON` | Services to start first |
| `CONNECT` | How to connect from the host, `'a; b'`. No passwords |
| `SEC_WARN` | Known local-dev weaknesses, `'check: description; ...'`. Reported as warn by `yarde security` |
| `DISABLED` | When set, `up` skips the service |

`yarde up` does not start a service for which `yarde lint` reports a FAIL.

## Using it alongside other container tools

yarde only handles containers and volumes whose names start with `yarde-`, and the `yardenet` network. If another tool is using the same host port, `yarde up` does not create a container and tells you which process holds the port. In that case create the service on another port with `--port auto:<port>`.

## Notes

- Nothing starts automatically after a reboot. Run `yarde recover`.
- `yarde reset <svc>` deletes the data volumes. There is no way to recover them.
- `yarde up` reuses an existing container. After editing `service.conf`, run `yarde restart <svc>`.

## Tests

```sh
tests/run.sh    # runs against stubs, no containers needed. The real ~/.yarde is not touched
```

## Security

yarde is for a single developer's local machine. It is not meant to hold production data or real credentials.

- The Redis, Kafka, OpenSearch, LocalStack and Prometheus templates start without authentication. Publishing on `127.0.0.1` only keeps the outside network away: other processes and accounts on the same machine, and requests sent by web pages you visit in a browser, still reach these ports.
- All services share the single `yardenet` network. Use `yarde new` only with images whose origin you know.
- `yarde security` checks the configuration, env file permissions and the addresses actually listened on. It exits 1 on any FAIL.
- The runtime's inspect command prints container env in plaintext. Do not share that output.
- `yarde remove` moves a definition, `service.env` included, to `~/.yarde/trash/` and deletes nothing. Delete it yourself when it is no longer needed.

Please report vulnerabilities through "Report a vulnerability" on the repository's Security tab rather than a public issue.

## License

MIT. See [LICENSE](LICENSE).

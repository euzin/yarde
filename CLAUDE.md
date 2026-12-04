# CLAUDE.md — yarde

컨테이너 기반 개발 인프라를 셋업·관리하는 CLI, 에이전트 스킬, Chrome 확장.
사람용 사용법은 `README.md`, 소비 프로젝트의 에이전트가 따르는 계약은 `docs/AGENT_CONTRACT.md`, 대화형 절차는 `skill/SKILL.md`. 이 문서는 **yarde 자체를 수정할 때**의 규칙이다.

## 불변 원칙

- 코드(`YARDE_DIR`, 이 저장소)와 사용자 데이터(`YARDE_HOME`, 기본 `~/.yarde`)를 섞지 않는다. 이 저장소에 서비스 인스턴스, 자격증명, 개인 경로(`/Users/...`)를 넣지 않는다 (테스트가 검사).
- 런타임 상태는 컨테이너 런타임에서만 읽는다. 상태 파일을 만들지 않는다.
- 포트는 `127.0.0.1`에만 게시한다. loopback이 아닌 `BIND_ADDR`은 lint FAIL이고 `up`이 거부한다. 이 제한을 푸는 변경은 네트워크 노출이라 승인이 필요하다.
- 비밀번호 값을 출력·로그·JSON에 내보내는 코드를 추가하지 않는다. `info`는 값을 가리고, `security`/`lint`는 키 이름과 `파일:줄`만 낸다.
- `reset`(볼륨 삭제)과 `remove`는 사용자 확인 후에만. yarde 코드가 디렉터리를 재귀 삭제하지 않는다 — 치울 것은 `$YARDE_HOME/trash/`로 옮긴다.
- yarde는 이름이 `yarde-`로 시작하는 컨테이너·볼륨만 다룬다. 다른 도구의 것을 멈추거나 지우는 코드를 넣지 않는다.

## 구조

- `bin/yarde` — bash CLI. 서브커맨드 본체와 디스패치.
- `lib/names.sh` — 접두사, 네트워크, 라벨, 로그 태그, native host 이름. 이름은 여기서만 정의한다.
- `lib/runtime_apple.sh` — 컨테이너 런타임을 아는 유일한 파일 (`rt_*` 함수). 다른 파일에서 런타임 바이너리를 직접 부르지 않는다 (테스트가 검사). 다른 런타임을 붙일 때는 같은 함수 집합을 구현한 파일을 추가하고 `bin/yarde`의 `YARDE_RUNTIME` 분기에 넣는다.
- `lib/common.sh` — `load_conf`, `conf_grammar`, `health_ok`, `conf_drifted` 등.
- `lib/lint.sh` — `yarde lint`와 `up`의 `lint_gate`.
- `lib/catalog.sh` + `lib/scaffold.py` — `catalog`/`add`/`new`/`ports`/`remove`. 서비스 디렉터리 생성과 비밀번호 생성은 `scaffold.py`가 한다.
- `lib/security.sh` — `yarde security`. `sec_emit LEVEL CHECK TARGET MSG`로만 출력.
- `lib/install.sh` — `setup`, `skill`, `extension`.
- `lib/json_emit.py` — `--json` 출력과 env 값 마스킹 (stdlib).
- `catalog/<tpl>/` — 템플릿. `service.conf`의 `__NAME__`은 인스턴스 이름으로 치환되고, `env.template`의 `{{random:N}}`, `{{uuid22}}`는 `add` 시점에 생성된다.
- `extension/` — Chrome MV3 사이드 패널과 native messaging host(`host/yarde_host.py`, `/usr/bin/python3` 3.9 호환, stdlib).
- `skill/SKILL.md` — Claude Code·Codex 공용 스킬. `yarde skill install`이 심링크한다.
- `tests/run.sh` — 스텁 런타임(`tests/stub/container`, `lsof`)과 임시 `YARDE_HOME`으로 실행. 변경 후 반드시 실행.

## 작업 규칙

- 새 서브커맨드는 `usage()`, 하단 `case` 디스패치, `tests/run.sh`, 필요하면 `skill/SKILL.md`에 함께 추가한다.
- `service.conf`에 새 KEY를 추가하면 `lib/common.sh`의 `CONF_KEYS`와 `load_conf` 초기화, `lint_service`, README 표를 같이 고친다. conf는 bash로 source 되므로 `conf_grammar`가 허용하는 형식을 넓히지 않는다.
- `EXTRA_FLAGS` 허용 목록(`lint.sh`의 `EXTRA_FLAGS_OK`)에는 포트 게시·마운트·네트워크·권한 상승 플래그를 넣지 않는다.
- 템플릿을 추가할 때는 실제 런타임에서 부팅과 health를 확인한 뒤에 넣는다. 검증하지 않은 템플릿을 카탈로그에 두지 않는다. `HEALTH_CMD`에 `$`가 있으면 작은따옴표로 쓰고(컨테이너의 sh가 확장), 비밀번호는 컨테이너 env를 참조한다.
- `up_one`은 `up_many`에서 `||` 문맥으로 호출돼 함수 안의 errexit가 꺼진다. 실패할 수 있는 단계마다 `|| return 1`을 붙인다.
- `lsof`는 `$LSOF_BIN`으로만 호출한다. 도구가 없을 때 점검을 조용히 건너뛰지 말고 warn을 낸다.
- 확장 host가 받는 명령은 `watch`, `pause`, `status`, `up`, `down`, `up-all`, `recover`뿐이다. `rm`/`reset`/`restart`/`exec`/`remove`를 추가하지 않는다. host는 yarde CLI만 호출하고 런타임이나 서비스 파일을 직접 읽지 않는다.
- 확장 패널은 폴링하지 않는다. host의 수집 루프 3개(상태 2초, health 10초, 메모리·CPU 연속)가 값이 바뀔 때 `snapshot`을 보낸다. 느린 값을 빠른 값과 한 응답에 묶지 않는다.
- `manifest.json`의 `key`가 확장 ID를 정한다. `key`를 바꾸면 `yarde extension install`을 다시 해야 한다.
- 런타임 바이너리는 `CONTAINER_BIN`이 있으면 그 경로, 없으면 `CONTAINER_BIN_CANDIDATES`(콜론 구분, 기본 `.pkg` 경로 → Homebrew 경로)에서 처음 실행 가능한 파일을 쓴다. `PATH`는 탐색하지 않는다.
- 테스트 환경변수: `CONTAINER_BIN`, `CONTAINER_BIN_CANDIDATES`, `LSOF_BIN`, `YARDE_HOME`, `CHROME_NM_DIR`, `CODEX_HOME`, `CLAUDE_CONFIG_DIR`.

## 알려진 함정 (Apple Container)

- 재부팅 후 자동 시작 없음 → `yarde recover`.
- named volume은 루트에 `lost+found`가 있는 root 소유 ext4다. 데이터 디렉터리는 마운트 한 단계 아래에 두고, 비root 이미지는 `RUN_AS="0:0"` 또는 entrypoint 스크립트로 처리한다.
- bind mount 대상은 디렉터리여야 한다 (단일 파일 불가).
- `up`은 기존 컨테이너를 재사용한다. conf 변경은 `restart`로 반영하고, 컨테이너의 `yarde.conf` 라벨(run 플래그 해시)과 현재 conf가 다르면 `up`/`doctor`가 경고한다.
- Chrome은 native host를 환경변수 없이 실행한다. `yarde extension install`이 만든 `$YARDE_HOME/run/yarde-host`가 `YARDE_HOME`을 넘기고, 설치 시점에 `CONTAINER_BIN`이 지정돼 있었으면 그 값도 넘긴다(`rt_launcher_env`). 자동 탐색된 경로는 launcher에 넣지 않는다.
- `HEALTH_CMD`는 컨테이너 안에서 실행되므로, 호스트→컨테이너 포트 전달이 깨져도 `up`은 healthy로 보고한다. 실제로 `yardenet` 네트워크 인스턴스 하나가 TCP 연결만 받고 데이터를 넘기지 않은 적이 있다 (같은 시점에 새로 만든 네트워크와 기본 네트워크는 정상). 호스트에서 응답이 없으면 `nc`로 확인하고, yarde 컨테이너를 `yarde rm`으로 내린 뒤 런타임에서 네트워크를 지우고 `yarde init`으로 다시 만든다 (볼륨은 유지된다).

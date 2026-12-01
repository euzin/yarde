# yarde — 소비 프로젝트용 계약

프로젝트 저장소에서 작업하는 에이전트가 로컬 인프라를 쓸 때 따르는 규칙이다. 서비스를 새로 정의하는 절차는 yarde 스킬(`skill/SKILL.md`)에 있다.

## 명령

```sh
yarde up-for <project>          # 등록된 프로젝트의 서비스를 모두 기동하고 엔드포인트 출력
yarde up <svc>...               # 개별 서비스 기동 (health 대기)
yarde status --json             # 상태: {system:{running}, services:[{name,state,health,ports,image,connect}]}
yarde info --json <svc|project> # 엔드포인트, 접속 방법, env 파일 경로, env 키 (자격증명 값은 가려짐)
yarde info --env-file <svc>     # 서비스 env 파일의 경로만 출력
yarde up --dry-run <svc>        # 실행될 플래그만 확인
yarde recover                   # 재부팅 후: init + up all
yarde doctor                    # 환경 점검 (포트 충돌, conf 변경 감지)
yarde logs [-f] [-n N] <svc>
yarde exec <svc> [cmd...]
```

`yarde`가 PATH에 없으면 사용자에게 checkout 위치를 묻는다.

## 접속

- 호스트는 항상 `127.0.0.1`이다. `localhost`는 쓰지 않는다 (`::1`에는 게시하지 않는다).
- 포트와 접속 방법은 문서에 적어 두지 말고 `yarde info <svc>`에서 얻는다. 포트는 장비마다 다를 수 있다.
- 자격증명은 `~/.yarde/services/<svc>/service.env`에만 있다. 애플리케이션은 이 파일을 읽거나, 사용자가 자기 환경에 주입한 환경변수를 참조한다.

## 규칙

- 프로젝트에 docker-compose 파일을 새로 만들지 않는다. 필요한 서비스가 없으면 yarde 스킬로 추가한다.
- `service.env`의 내용을 출력하거나, 프로젝트 파일에 복사하거나, 커밋하지 않는다.
- `yarde reset <svc>`(데이터 볼륨 삭제)와 `yarde remove <svc>`는 사용자가 명시적으로 요청할 때만 실행하고, `--yes`를 스스로 붙이지 않는다.
- `service.conf`를 고쳤으면 `yarde restart <svc>`로 반영한다.
- 이름이 `yarde-`로 시작하지 않는 컨테이너는 건드리지 않는다.

## 프로젝트에 붙여 넣을 안내

```markdown
## 로컬 인프라

이 프로젝트의 DB·큐 등은 yarde로 띄운다: `yarde up-for <project>`.
엔드포인트와 env 파일 경로는 `yarde info <project>`로 확인한다. 접속 호스트는 `127.0.0.1`.
```

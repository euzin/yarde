#!/usr/bin/env bash
# yarde tests — no real containers needed (a stub runtime binary stands in), and the user's real
# data directory is never touched: everything runs against fixture homes under one mktemp dir.
# Usage: tests/run.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export CONTAINER_BIN="$ROOT/tests/stub/container"
export LSOF_BIN="$ROOT/tests/stub/lsof"   # port preflight and security --live read listeners via this
unset YARDE_DIR YARDE_BIN YARDE_RUNTIME STUB_SYSTEM STUB_LSOF_ADDR STUB_INSPECT_JSON STUB_ARGS_LOG STUB_EXEC_SLEEP STUB_EXEC_FAIL
YARDE="$ROOT/bin/yarde"
T="$(mktemp -d)"
export YARDE_HOME="$T/home"
case "$YARDE_HOME" in ''|"$HOME/.yarde") echo "refusing to run against the real data directory"; exit 1;; esac
PASS=0 FAIL=0

check() { # check <name> <command...>
    local name="$1"; shift
    if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "ok    $name"
    else FAIL=$((FAIL+1)); echo "FAIL  $name"; fi
}
# Capture first: `grep -q` exiting early would SIGPIPE the writer and trip pipefail.
out_has() { local pat="$1" out; shift; out="$("$@" 2>&1)"; grep -q -- "$pat" <<<"$out"; }
out_lacks() { local pat="$1" out; shift; out="$("$@" 2>&1)"; ! grep -q -- "$pat" <<<"$out"; }
fails() { ! "$@"; }
exits() { local want="$1"; shift; "$@" >/dev/null 2>&1; [ $? = "$want" ]; }
json_ok() { "$@" 2>/dev/null | python3 -c 'import json,sys; json.load(sys.stdin)'; }
json_expr() { local expr="$1"; shift; "$@" 2>/dev/null | python3 -c "import json,sys; d=json.load(sys.stdin); sys.exit(0 if ($expr) else 1)"; }
mode_of() { stat -f '%Lp' "$1" 2>/dev/null || stat -c '%a' "$1"; }
conf() { echo "$YARDE_HOME/services/$1/service.conf"; }

# --- catalog: every template instantiates, lints clean and publishes on loopback ---
check "catalog lists templates" out_has "^redis " "$YARDE" catalog
check "catalog --json is valid and has ports" json_expr "any(t['name']=='redis' and t['ports'][0]['host']==6379 for t in d['templates'])" "$YARDE" catalog --json
for tpl in $(ls "$ROOT/catalog"); do
    check "add $tpl from the catalog" "$YARDE" add "$tpl"
    check "lint $tpl: no FAIL" "$YARDE" lint "$tpl"
    check "up --dry-run $tpl publishes only on 127.0.0.1" bash -c '
        out="$("'"$YARDE"'" up --dry-run "'"$tpl"'" 2>&1)"; grep -q -- "-p 127.0.0.1:" <<<"$out" && ! grep -Eq -- "-p [0-9]+:" <<<"$out"'
    check "$tpl: no placeholder or template file left behind" bash -c '
        ! grep -rq "__NAME__\|{{" "'"$YARDE_HOME"'/services/'"$tpl"'" && [ ! -e "'"$YARDE_HOME"'/services/'"$tpl"'/env.template" ]'
done
check "catalog templates carry no credentials" bash -c '! grep -rEiq "(PASSWORD|SECRET|TOKEN|AUTH)[A-Za-z_]*=[A-Za-z0-9]" "'"$ROOT"'/catalog" --include=service.conf'
check "add creates the data directory with mode 700" bash -c '[ "$(stat -f %Lp "'"$YARDE_HOME"'" 2>/dev/null || stat -c %a "'"$YARDE_HOME"'")" = 700 ]'
check "add generates a 0600 env file" bash -c '[ "$(stat -f %Lp "'"$YARDE_HOME"'/services/postgres/service.env" 2>/dev/null || stat -c %a "'"$YARDE_HOME"'/services/postgres/service.env")" = 600 ]'
check "add refuses an existing name" fails "$YARDE" add redis
check "add refuses an unknown template" fails "$YARDE" add nosuch
check "add rejects a path-like name (exit 2)" exits 2 "$YARDE" add ../x --from redis
check "add --dry-run creates nothing" bash -c '"'"$YARDE"'" add dry --from redis --dry-run && [ ! -e "'"$YARDE_HOME"'/services/dry" ]'
check "add --port remaps the host port and the connect hint" bash -c '
    "'"$YARDE"'" add pg2 --from postgres --port 15432:5432 &&
    grep -q "^PORTS=\"15432:5432\"" "'"$YARDE_HOME"'/services/pg2/service.conf" &&
    grep -q "psql -h 127.0.0.1 -p 15432 " "'"$YARDE_HOME"'/services/pg2/service.conf"'
check "two adds of one template get different passwords" bash -c '
    a="$(grep POSTGRES_PASSWORD "'"$YARDE_HOME"'/services/postgres/service.env")"
    b="$(grep POSTGRES_PASSWORD "'"$YARDE_HOME"'/services/pg2/service.env")"; [ -n "$a" ] && [ "$a" != "$b" ]'
check "add with a host port another service declares is rejected and moved aside" bash -c '
    ! "'"$YARDE"'" add pg3 --from postgres && [ ! -e "'"$YARDE_HOME"'/services/pg3" ] && ls "'"$YARDE_HOME"'"/trash/pg3-rejected-* >/dev/null'
check "add --port auto skips declared host ports" bash -c '
    "'"$YARDE"'" add r2 --from redis --port auto:6379 && ! grep -q "^PORTS=\"6379:" "'"$YARDE_HOME"'/services/r2/service.conf"'
check "add --port auto keeps the default port when nothing declares it" bash -c '
    YARDE_PORT_PROBE=0 YARDE_HOME="'"$T"'/h2" "'"$YARDE"'" add clickhouse --port auto:8123 --port auto:9000 --port auto:9009 &&
    grep -q "^PORTS=\"8123:8123 9000:9000 9009:9009\"" "'"$T"'/h2/services/clickhouse/service.conf"'
check "add --port auto moves only past ports that are declared" bash -c '
    YARDE_PORT_PROBE=0 YARDE_HOME="'"$T"'/h2" "'"$YARDE"'" add ch2 --from clickhouse --port auto:8123 --port auto:9000 --port auto:9009 &&
    grep -q "^PORTS=\"8124:8123 9001:9000 9010:9009\"" "'"$T"'/h2/services/ch2/service.conf" && grep -q "http://127.0.0.1:8124" "'"$T"'/h2/services/ch2/service.conf"'
check "volumes are named after the service instance" out_has "-v yarde-r2-data:/data" "$YARDE" up --dry-run r2
check "kafka cluster id is generated (22 chars)" bash -c 'grep -Eq "^CLUSTER_ID=[A-Za-z0-9_-]{22}$" "'"$YARDE_HOME"'/services/kafka/service.env"'

# --- new: any image ---
check "new scaffolds a service for an arbitrary image" "$YARDE" new search --image "docker.io/opensearchproject/opensearch:2.19.1" \
    --port 19200:9200 --volume data:/usr/share/opensearch/data --env discovery.type=single-node --secret ADMIN_PW:20 \
    --health 'curl -s http://127.0.0.1:9200/_cluster/health' --memory 2g --cpus 2 --args "--flag=1"
check "new: lint passes" "$YARDE" lint search
check "new: dry-run has the image, port, volume and args" bash -c '
    out="$("'"$YARDE"'" up --dry-run search 2>&1)"
    grep -q -- "-p 127.0.0.1:19200:9200" <<<"$out" && grep -q -- "-v yarde-search-data:/usr/share/opensearch/data" <<<"$out" && grep -q -- "opensearch:2.19.1 --flag=1" <<<"$out"'
check "new: secret is generated into a 0600 env file" bash -c '
    grep -Eq "^ADMIN_PW=[A-Za-z0-9]{20}$" "'"$YARDE_HOME"'/services/search/service.env" && [ "$(stat -f %Lp "'"$YARDE_HOME"'/services/search/service.env" 2>/dev/null || stat -c %a "'"$YARDE_HOME"'/services/search/service.env")" = 600 ]'
check "new: default connect hint is the published endpoint" out_has "connect: 127.0.0.1:19200" "$YARDE" info search
check "new --port auto skips a declared port" bash -c '
    "'"$YARDE"'" new s2 --image x/y:1 --port auto:19200 && ! grep -q "^PORTS=\"19200:" "'"$YARDE_HOME"'/services/s2/service.conf"'
check "new rejects an image with shell characters" fails "$YARDE" new bad1 --image 'x:1"; id; "'
check "new rejects a command substitution in --image" fails "$YARDE" new bad1 --image 'x:$(id)'
check "new rejects a value that needs both quote styles" fails "$YARDE" new bad1 --image x:1 --health "a'b\$c"
check "new rejects a host-path volume" fails "$YARDE" new bad1 --image x:1 --volume /etc:/etc
check "new without a tag is rejected by lint and not added" bash -c '! "'"$YARDE"'" new bad2 --image x/y --port auto:18001 && [ ! -e "'"$YARDE_HOME"'/services/bad2" ]'
check "new left nothing behind for rejected input" bash -c '[ ! -e "'"$YARDE_HOME"'/services/bad1" ]'
check "a single-quoted value keeps its dollar sign for the container" bash -c '
    "'"$YARDE"'" new s3 --image x/y:1 --port auto:18002 --health "test -n \"\$HOME\"" && grep -q "^HEALTH_CMD=.test -n \"\$HOME\".$" "'"$YARDE_HOME"'/services/s3/service.conf"'

# --- lint: what an agent-written conf must not do ---
mkdir -p "$YARDE_HOME/services/evil"
evil() { printf '%s\n' "$@" > "$(conf evil)"; }
evil 'IMAGE="x/y:1"' 'ARGS="$(touch '"$T"'/pwned)"'
check "lint FAILs a command substitution" out_has "FAIL.*\[syntax\]" "$YARDE" lint evil
check "lint exits 1 on FAIL" fails "$YARDE" lint evil
check "a conf with a command substitution is never executed" bash -c '
    "'"$YARDE"'" up --dry-run evil >/dev/null 2>&1; "'"$YARDE"'" status --json >/dev/null 2>&1; "'"$YARDE"'" list >/dev/null 2>&1
    "'"$YARDE"'" doctor >/dev/null 2>&1; "'"$YARDE"'" security --static >/dev/null 2>&1; [ ! -e "'"$T"'/pwned" ]'
check "up refuses a conf that is not loadable" fails "$YARDE" up --dry-run evil
check "status marks an unloadable service as invalid" json_expr "[s for s in d['services'] if s['name']=='evil'][0]['state']=='invalid'" "$YARDE" status --json
evil 'IMAGE="x/y:1"' 'ARGS="`id`"'
check "lint FAILs backticks" out_has "FAIL.*\[syntax\]" "$YARDE" lint evil
evil 'IMAGE="x/y:1"' 'export FOO=1'
check "lint FAILs a line that is not KEY=value" out_has "FAIL.*\[syntax\]" "$YARDE" lint evil
evil 'IMAGE="x/y:1"' 'PATH="/tmp"'
check "lint FAILs an unknown key" out_has "unknown key PATH" "$YARDE" lint evil
evil 'IMAGE="x/y:1"' 'PORTS="18100:80"' 'BIND_ADDR="0.0.0.0"'
check "lint FAILs BIND_ADDR 0.0.0.0" out_has "FAIL.*\[ports\].*beyond loopback" "$YARDE" lint evil
check "up refuses a service that fails lint" bash -c '! "'"$YARDE"'" up --dry-run evil 2>&1 | grep -q "would run"'
evil 'IMAGE="x/y:1"' 'PORTS="6379:80"'
check "lint FAILs a host port another service declares" out_has "FAIL.*\[ports\].*6379" "$YARDE" lint evil
evil 'IMAGE="x/y:1"' 'EXTRA_FLAGS="--privileged"'
check "lint FAILs EXTRA_FLAGS --privileged" out_has "FAIL.*\[flags\].*--privileged" "$YARDE" lint evil
evil 'IMAGE="x/y:1"' 'EXTRA_FLAGS="-p 0.0.0.0:1:1"'
check "lint FAILs a publish flag smuggled through EXTRA_FLAGS" out_has "FAIL.*\[flags\]" "$YARDE" lint evil
evil 'IMAGE="x/y:1"' 'EXTRA_FLAGS="-v /:/host"'
check "lint FAILs a volume flag smuggled through EXTRA_FLAGS" out_has "FAIL.*\[flags\]" "$YARDE" lint evil
evil 'IMAGE="x/y:1"' 'DATA_VOLUMES="/etc:/etc"'
check "lint FAILs a host path as a volume" out_has "FAIL.*\[volumes\]" "$YARDE" lint evil
evil 'IMAGE="x/y:1"' 'DATA_VOLUMES="devenv-redis-data:/data"'
check "lint FAILs another tool's volume" out_has "FAIL.*\[volumes\]" "$YARDE" lint evil
evil 'IMAGE="x/y:1"' 'BIND_MOUNTS="/etc:/etc:ro"'
check "lint FAILs a bind mount outside the service directory" out_has "FAIL.*\[mounts\]" "$YARDE" lint evil
mkdir -p "$YARDE_HOME/services/evil/init"
evil 'IMAGE="x/y:1"' 'BIND_MOUNTS="$SERVICE_DIR/init:/x,source=/etc:ro"'
check "lint FAILs a comma (extra --mount field) in a bind mount" out_has "FAIL.*\[mounts\].*','" "$YARDE" lint evil
evil 'IMAGE="x/y:1"' 'BIND_MOUNTS="$SERVICE_DIR/init:relative:ro"'
check "lint FAILs a bind mount target that is not an absolute path" out_has "FAIL.*\[mounts\]" "$YARDE" lint evil
ln -s /etc "$YARDE_HOME/services/evil/link"
evil 'IMAGE="x/y:1"' 'BIND_MOUNTS="$SERVICE_DIR/link:/host:ro"'
check "lint FAILs a bind mount whose source is a symlink out of the service directory" out_has "FAIL.*\[mounts\].*symlink" "$YARDE" lint evil
rm "$YARDE_HOME/services/evil/link"
evil 'IMAGE="x/y:1"' 'BIND_MOUNTS="$SERVICE_DIR/init:/x:ro"'
check "lint accepts a read-only bind mount inside the service directory" out_lacks "\[mounts\]" "$YARDE" lint evil
rmdir "$YARDE_HOME/services/evil/init"
evil 'IMAGE="x/y:1"' 'DATA_VOLUMES="yarde-postgres-data:/data"'
check "lint FAILs another service's volume" out_has "FAIL.*\[volumes\].*yarde-evil-<role>" "$YARDE" lint evil
evil 'IMAGE="-x/y:1"'
check "lint FAILs an image that starts with a dash" out_has "FAIL.*\[image\].*start with" "$YARDE" lint evil
evil 'IMAGE="x/y:1"' 'PORTS="18100:80"' 'BIND_ADDR="127.0.0.1.example"'
check "lint FAILs a BIND_ADDR that only starts with 127." out_has "FAIL.*\[ports\].*beyond loopback" "$YARDE" lint evil
evil 'IMAGE="x/y:1"' "ARGS='--include=* /*'"
check "ARGS reach the runtime without pathname expansion" bash -c 'cd / && "'"$YARDE"'" up --dry-run evil 2>&1 | grep -qF -- "x/y:1 --include=* /*"'
evil 'IMAGE="x/y:1"' "HEALTH_CMD='tool -u a -p zzfakepw2'"
check "lint FAILs a password argument in HEALTH_CMD" out_has "FAIL.*\[health\]" "$YARDE" lint evil
evil 'IMAGE="x/y:1"' "CONNECT='mysql://u:zzfakepw4@127.0.0.1:3306/db'"
check "lint FAILs user:password@ in CONNECT" out_has "FAIL.*\[connect\]" "$YARDE" lint evil
check "lint output never repeats the conf's secret-looking values" out_lacks zzfakepw "$YARDE" lint evil
evil 'IMAGE="x/y:1"' "CONNECT='psql -h localhost'"
check "lint FAILs localhost in CONNECT" out_has "FAIL.*\[connect\].*localhost" "$YARDE" lint evil
evil 'IMAGE="x/y"'
check "lint FAILs an image without a tag" out_has "FAIL.*\[image\]" "$YARDE" lint evil
evil 'IMAGE="x/y:1"' 'DEPENDS_ON="ghost"'
check "lint FAILs an unknown dependency" out_has "FAIL.*\[depends\]" "$YARDE" lint evil
check "lint --json is valid and counts the FAIL" bash -c '
    out="$("'"$YARDE"'" lint evil --json 2>/dev/null)"; python3 -c "import json,sys; d=json.loads(sys.argv[1]); sys.exit(0 if d[\"summary\"][\"fail\"]>=1 else 1)" "$out"'
check "doctor reports lint failures" out_has "FAIL  lint" "$YARDE" doctor
rm -f "$(conf evil)"; rmdir "$YARDE_HOME/services/evil"

# --- CLI: system down ---
export STUB_SYSTEM=down
check "status --json is valid JSON" json_ok "$YARDE" status --json
check "status --json (system down): every service unknown" \
    json_expr "all(s['state']=='unknown' and s['health']=='unknown' for s in d['services'])" "$YARDE" status --json
check "status --json service objects carry no extra fields (no HEALTH_CMD/env)" \
    json_expr "all(set(s)=={'name','state','health','ports','image','connect'} for s in d['services'])" "$YARDE" status --json
check "status (table) fails when system is down" fails "$YARDE" status
check "up needs the container system" fails "$YARDE" up redis
check "up --dry-run works with system down" out_has "dry-run" "$YARDE" up --dry-run redis
check "up --dry-run labels the container with a conf hash" out_has "-l yarde.conf=[0-9]" "$YARDE" up --dry-run redis
check "up --dry-run names the container with the yarde prefix" out_has "--name yarde-redis --network yardenet" "$YARDE" up --dry-run redis
check "up --dry-run mysql mounts conf.d read-only" out_has "target=/etc/mysql/conf.d,readonly" "$YARDE" up --dry-run mysql
check "up --dry-run kafka overrides the entrypoint" out_has "--entrypoint /kafka-init/run.sh" "$YARDE" up --dry-run kafka
check "up --dry-run neo4j starts as uid 0 (RUN_AS)" out_has "--uid 0 --gid 0" "$YARDE" up --dry-run neo4j
check "info --json (service) has endpoints and connect hints" \
    json_expr "d['services'][0]['endpoints']==['127.0.0.1:6379'] and d['services'][0]['connect']==['redis-cli -h 127.0.0.1 -p 6379']" "$YARDE" info --json redis
check "info rejects unknown name" fails "$YARDE" info --json nope
PW="$(sed -n 's/^POSTGRES_PASSWORD=//p' "$YARDE_HOME/services/postgres/service.env")"
check "fixture password exists" test -n "$PW"
check "info never prints the password" out_lacks "$PW" "$YARDE" info postgres
check "info shows the key masked and non-secret values in clear" bash -c '
    out="$("'"$YARDE"'" info postgres)"; grep -q "POSTGRES_PASSWORD=\*\*\*\*\*\*\*\*" <<<"$out" && grep -q "POSTGRES_USER=app" <<<"$out"'
check "info --json never contains the password" out_lacks "$PW" "$YARDE" info --json postgres
check "info --json gives the env file path" json_expr "d['services'][0]['env_file'].endswith('/services/postgres/service.env')" "$YARDE" info --json postgres
check "info --show-secrets is refused when output is not a terminal" bash -c '! "'"$YARDE"'" info --show-secrets postgres 2>&1 | grep -qF -- "'"$PW"'"'
check "info --env-file prints only the path" bash -c '[ "$("'"$YARDE"'" info --env-file postgres)" = "'"$YARDE_HOME"'/services/postgres/service.env" ]'
check "info masks a key marked as secret by yarde new" bash -c '
    "'"$YARDE"'" new s4 --image x/y:1 --port auto:18003 --secret OPAQUE >/dev/null && "'"$YARDE"'" info s4 | grep -q "OPAQUE=\*\*\*\*\*\*\*\*"'
check "info masks a URL that embeds a password, whatever the key is called" bash -c '
    "'"$YARDE"'" new s5 --image x/y:1 --port auto:18004 --env "UPSTREAM=amqp://u:zzfakepw9@10.0.0.1/" >/dev/null 2>&1 &&
    ! "'"$YARDE"'" info s5 | grep -q zzfakepw9 && ! "'"$YARDE"'" info --json s5 | grep -q zzfakepw9 && "'"$YARDE"'" info s5 | grep -q "UPSTREAM=\*\*\*\*\*\*\*\*"'
check "new warns when a credential is typed as --env, without echoing it" bash -c '
    out="$("'"$YARDE"'" new s6 --image x/y:1 --port auto:18005 --env API_TOKEN=zzfakepw8 2>&1)"
    grep -q "warn: --env API_TOKEN" <<<"$out" && ! grep -q zzfakepw8 <<<"$out"'
check "new rejects a short --secret length" bash -c '! "'"$YARDE"'" new s7 --image x/y:1 --secret PW:4 && [ ! -e "'"$YARDE_HOME"'/services/s7" ]'
check "info rejects a path-like project name" bash -c '
    printf "NOTES=\"outside\"\n" > "'"$T"'/outside.conf"; ! "'"$YARDE"'" info ../../outside 2>&1 | grep -q "notes: outside"'
check "security never prints the password" out_lacks "$PW" "$YARDE" security --static
check "lint never prints the password" out_lacks "$PW" "$YARDE" lint
check "ports --json lists declared host ports" json_expr "any(p['service']=='redis' and p['host']==6379 for p in d['ports'])" "$YARDE" ports --json
check "unsupported YARDE_RUNTIME is refused" fails env YARDE_RUNTIME=docker "$YARDE" list
if command -v shellcheck >/dev/null 2>&1; then
    check "shellcheck: bin/yarde and lib/*.sh" shellcheck -S error -x "$ROOT/bin/yarde" "$ROOT"/lib/*.sh
else
    echo "skip  shellcheck not installed"
fi

# --- CLI: system up (stub: yarde-redis and a foreign devenv-redis are running) ---
export STUB_SYSTEM=up
check "status --json (system up): redis running" \
    json_expr "[s for s in d['services'] if s['name']=='redis'][0]['state']=='running'" "$YARDE" status --json
check "status ignores another tool's container of the same service" \
    json_expr "[s for s in d['services'] if s['name']=='postgres'][0]['state']=='absent' and len([s for s in d['services'] if s['name']=='redis'])==1" "$YARDE" status --json
check "status --json keeps the service order (rows are computed concurrently)" bash -c '
    want="$(ls "'"$YARDE_HOME"'/services" | tr "\n" " " | sed "s/ $//")"
    [ "$("'"$YARDE"'" status --json | python3 -c "import json,sys; print(\" \".join(s[\"name\"] for s in json.load(sys.stdin)[\"services\"]))")" = "$want" ]'
check "status --json --no-health runs no probe and reports unknown" bash -c '
    t0=$(date +%s)
    STUB_EXEC_SLEEP=20 "'"$YARDE"'" status --json --no-health |
        python3 -c "import json,sys; d=json.load(sys.stdin); r=[s for s in d[\"services\"] if s[\"name\"]==\"redis\"][0]; sys.exit(0 if r[\"state\"]==\"running\" and r[\"health\"]==\"unknown\" else 1)" &&
    [ $(( $(date +%s) - t0 )) -lt 10 ]'
check "status --json caps a hung health probe (UNHEALTHY, no stall)" bash -c '
    t0=$(date +%s)
    STUB_EXEC_SLEEP=20 HEALTH_EXEC_TIMEOUT=1 "'"$YARDE"'" status --json |
        python3 -c "import json,sys; d=json.load(sys.stdin); sys.exit(0 if [s for s in d[\"services\"] if s[\"name\"]==\"redis\"][0][\"health\"]==\"UNHEALTHY\" else 1)" &&
    [ $(( $(date +%s) - t0 )) -lt 15 ]'
check "status rejects unknown options (exit 2)" exits 2 "$YARDE" status --bogus
check "stats --json reports only yarde containers" json_expr "[s['name'] for s in d['stats']]==['redis'] and d['stats'][0]['mem']==1048576" "$YARDE" stats --json
check "doctor notes containers that yarde does not manage" out_has "not managed by yarde: devenv-redis" "$YARDE" doctor
AL="$T/args.log"
check "logs -n passes the line count to the runtime" bash -c 'STUB_ARGS_LOG="'"$AL"'" "'"$YARDE"'" logs -n 50 redis && grep -q "logs -n 50 yarde-redis" "'"$AL"'"'
check "logs rejects a non-numeric -n (exit 2)" exits 2 "$YARDE" logs -n abc redis
check "exec targets the yarde container" bash -c ': > "'"$AL"'"; STUB_ARGS_LOG="'"$AL"'" "'"$YARDE"'" exec redis redis-cli ping </dev/null && grep -q "exec yarde-redis redis-cli ping" "'"$AL"'"'

# up: creation, port preflight, partial failure
: > "$AL"
check "up creates an absent service through the runtime" bash -c 'STUB_ARGS_LOG="'"$AL"'" "'"$YARDE"'" up r2 && grep -q "container run --progress none -d -l yarde.conf=.* --name yarde-r2 " "'"$AL"'"'
: > "$AL"
check "up fails with a clear message when a host port is already held" bash -c '
    out="$(STUB_LSOF_ADDR=127.0.0.1 STUB_ARGS_LOG="'"$AL"'" "'"$YARDE"'" up postgres 2>&1)"; rc=$?
    [ "$rc" = 1 ] && grep -q "host port 5432 is held by stub (pid 1)" <<<"$out"'
check "up with a held port never creates a container or a volume" bash -c '! grep -q "container run\|volume create" "'"$AL"'"'
check "new: a service with a health probe and no ports" "$YARDE" new slow --image x/y:1 --health true --health-timeout 1
check "up reports a stalled image pull instead of hanging" bash -c '
    printf "#!/bin/sh\\ncase \"\$1\" in run) sleep 30;; system) exit 0;; list) exit 0;; esac\\nexit 0\\n" > "'"$T"'/slowrt" && chmod 755 "'"$T"'/slowrt"
    out="$(CONTAINER_BIN="'"$T"'/slowrt" YARDE_RUN_TIMEOUT=1 "'"$YARDE"'" up s3 2>&1)"; rc=$?
    [ "$rc" = 1 ] && grep -q "did not finish within 1s" <<<"$out"'
check "up continues past a failed service and exits 1" bash -c '
    out="$(STUB_EXEC_FAIL=yarde-slow "'"$YARDE"'" up slow redis 2>&1)"; rc=$?
    [ "$rc" = 1 ] && grep -q "redis: already running" <<<"$out" && grep -q "failed to start: slow" <<<"$out"'
check "up succeeds when every service is healthy" "$YARDE" up slow redis
check "down stops a running service" out_has "redis: stopping" "$YARDE" down redis
: > "$AL"
check "reset --yes deletes only the service's own yarde volumes" bash -c 'STUB_ARGS_LOG="'"$AL"'" "'"$YARDE"'" reset redis --yes && grep -q "volume rm yarde-redis-data" "'"$AL"'" && ! grep -q "volume rm devenv" "'"$AL"'"'
printf 'DATA_VOLUMES="yarde-redis-data:/data yarde-postgres-data:/pg"\n' >> "$(conf redis)"
: > "$AL"
check "reset skips a volume that belongs to another service" bash -c '
    STUB_ARGS_LOG="'"$AL"'" "'"$YARDE"'" reset redis --yes >/dev/null 2>&1; ! grep -q "volume rm yarde-postgres-data" "'"$AL"'"'
sed -i.bak '$d' "$(conf redis)" && rm -f "$(conf redis).bak"
check "reset without --yes aborts on anything but y" bash -c '! echo n | "'"$YARDE"'" reset redis'

# conf drift: the container's yarde.conf label vs the current conf (redis is "running" in the stub)
DJ='[{"configuration":{"labels":{"yarde.conf":"1"}}}]'
check "up warns when the conf changed since the container was created" out_has "yarde restart redis" env STUB_INSPECT_JSON="$DJ" "$YARDE" up redis
check "up does not warn when the label matches" bash -c '
    h="$("'"$YARDE"'" up --dry-run redis 2>&1 | sed -n "s/.*yarde.conf=\([0-9]*\).*/\1/p")"
    ! STUB_INSPECT_JSON="[{\"configuration\":{\"labels\":{\"yarde.conf\":\"$h\"}}}]" "'"$YARDE"'" up redis 2>&1 | grep -q "yarde restart"'
check "up does not warn when inspect gives no data" out_lacks "yarde restart" "$YARDE" up redis
check "doctor reports conf drift" out_has "redis: service.conf changed" env STUB_INSPECT_JSON="$DJ" "$YARDE" doctor

# --- projects ---
check "register writes a project conf" bash -c \
    '"'"$YARDE"'" register demo --services "redis postgres" --dir /nonexistent --runtime py && grep -q "SERVICES=\"redis postgres\"" "'"$YARDE_HOME"'/projects/demo.conf"'
check "info --json (project) lists services" json_expr "d['project']['services']==['redis','postgres']" "$YARDE" info demo --json
check "up-for --dry-run prints what would run" out_has "would run" "$YARDE" up-for --dry-run demo
check "doctor warns on missing PROJECT_DIR" out_has "PROJECT_DIR does not exist" "$YARDE" doctor
check "register rejects unknown service" fails "$YARDE" register demo2 --services nosuch
check "register refuses to overwrite an existing project" fails "$YARDE" register demo --services redis
check "register --force overwrites" "$YARDE" register demo --services redis --dir /nonexistent --runtime go --force
check "register rejects a path-like name (exit 2)" bash -c '"'"$YARDE"'" register ../x --services redis >/dev/null 2>&1; [ $? = 2 ] && [ ! -e "'"$YARDE_HOME"'/x.conf" ]'
check "register rejects a command substitution in --notes" bash -c '! "'"$YARDE"'" register demo3 --services redis --notes "\$(id)" && [ ! -e "'"$YARDE_HOME"'/projects/demo3.conf" ]'
check "register rejects a double quote in --notes" fails "$YARDE" register demo3 --services redis --notes 'a"b'
check "register default dir is the current directory" bash -c 'cd "'"$T"'" && "'"$YARDE"'" register demo4 --services redis && grep -q "PROJECT_DIR=\"$(pwd)\"" "'"$YARDE_HOME"'/projects/demo4.conf"'
check "a hand-edited project conf with a command substitution is refused, not executed" bash -c '
    printf "SERVICES=\"redis\"\nNOTES=\"\$(touch '"$T"'/pwned2)\"\n" > "'"$YARDE_HOME"'/projects/bad.conf"
    "'"$YARDE"'" info bad >/dev/null 2>&1; "'"$YARDE"'" doctor >/dev/null 2>&1; [ ! -e "'"$T"'/pwned2" ]'
rm -f "$YARDE_HOME/projects/bad.conf"
check "doctor flags unknown service in project conf" bash -c '
    printf "SERVICES=\"redis ghost\"\n" > "'"$YARDE_HOME"'/projects/bad.conf"; "'"$YARDE"'" doctor 2>&1 | grep -q "unknown service .ghost."'
rm -f "$YARDE_HOME/projects/bad.conf"

# --- remove ---
check "remove refuses while the container exists" fails "$YARDE" remove redis
check "remove refuses a service a project uses" bash -c '"'"$YARDE"'" register usesr2 --services r2 --dir /nonexistent && ! "'"$YARDE"'" remove r2 2>&1 | grep -q "moved to"'
check "remove refuses when the system is down" fails env STUB_SYSTEM=down "$YARDE" remove s2
: > "$AL"
check "remove moves the definition to trash and touches no volume" bash -c '
    STUB_ARGS_LOG="'"$AL"'" "'"$YARDE"'" remove search | grep -q "NOT touched: yarde-search-data" &&
    [ ! -e "'"$YARDE_HOME"'/services/search" ] && ls "'"$YARDE_HOME"'"/trash/search-*/service.conf >/dev/null && ! grep -q "volume rm" "'"$AL"'"'

# --- security audit (own fixture home with FAKE secrets) ---
SEC="$T/sec"
mkdir -p "$SEC/services/redis" "$SEC/projects"; chmod 755 "$SEC"
cat > "$SEC/services/redis/service.conf" <<'CONF'
IMAGE="redis:latest"
PORTS="17481:6379"
ARGS="redis-server"
EXTRA_FLAGS="--privileged"
RUN_AS="0:0"
HEALTH_CMD="tool -u a -p zzfakepw2"
SEC_WARN='no-auth: no requirepass'
CONF
printf 'REDIS_PASSWORD=zzfakepw1\nLOG=info\n' > "$SEC/services/redis/service.env"; chmod 644 "$SEC/services/redis/service.env"
printf 'SERVICES="redis"\nNOTES="conn: mysql://u:zzfakepw4@localhost:3306/db"\n' > "$SEC/projects/p.conf"
secrun() { env YARDE_HOME="$SEC" "$@"; }
SJ='[{"configuration":{"publishedPorts":[{"hostAddress":"0.0.0.0","hostPort":6379,"containerPort":6379,"proto":"tcp","count":1}],"initProcess":{"user":{"id":{"uid":0,"gid":0}}}}}]'

check "security: privileged container is FAIL" out_has "FAIL.*\[run-as-root\]" secrun "$YARDE" security --static
check "security: RUN_AS root is warn" out_has "warn .*\[run-as-root\]" secrun "$YARDE" security --static
check "security: exits 1 when a FAIL exists" fails secrun "$YARDE" security --static
check "security: floating image tag is warn" out_has "warn .*\[image-pin\]" secrun "$YARDE" security --static
check "security: credential keys in env file are warn (names only)" out_has "REDIS_PASSWORD" secrun "$YARDE" security --static
check "security: a readable env file holding credentials is FAIL" out_has "FAIL .*\[file-perm\].*644" secrun "$YARDE" security --static
check "security: HEALTH_CMD password argument is warn" out_has "HEALTH_CMD" secrun "$YARDE" security --static
check "security: SEC_WARN from the conf is reported" out_has "warn .*\[no-auth\] redis: no requirepass" secrun "$YARDE" security --static
check "security: a data directory others can read is FAIL" out_has "FAIL .*\[file-perm\] YARDE_HOME" secrun "$YARDE" security --static
check "security: project notes localhost reported as file:line" out_has "projects/p.conf:2.*localhost" secrun "$YARDE" security --static
check "security: project notes credential pattern reported as file:line" out_has "projects/p.conf:2.*credential pattern" secrun "$YARDE" security --static
check "security: text output never leaks secret values" out_lacks zzfakepw secrun "$YARDE" security --static
check "security --json never leaks secret values" out_lacks zzfakepw secrun "$YARDE" security --static --json
check "security --json is valid and summary matches findings" bash -c '
    out="$(YARDE_HOME="'"$SEC"'" "'"$YARDE"'" security --static --json 2>/dev/null)"   # exits 1 (FAIL present) by design
    python3 -c "import json,sys; d=json.loads(sys.argv[1]); f=d[\"findings\"]; s=d[\"summary\"]; sys.exit(0 if s[\"fail\"]>=1 and s[\"fail\"]==len([x for x in f if x[\"level\"]==\"FAIL\"]) and s[\"warn\"]==len([x for x in f if x[\"level\"]==\"warn\"]) else 1)" "$out"'
check "security rejects unknown options (exit 2)" exits 2 "$YARDE" security --bogus
check "security: default loopback bind is ok" out_has "ok .*\[ports-bind\]" secrun "$YARDE" security --static
printf 'BIND_ADDR="0.0.0.0"\n' >> "$SEC/services/redis/service.conf"
check "security: BIND_ADDR 0.0.0.0 is FAIL" out_has "FAIL .*\[ports-bind\]" secrun "$YARDE" security --static

# warn-only config => exit 0
printf 'IMAGE="redis:latest"\nPORTS="17481:6379"\nARGS="redis-server"\n' > "$SEC/services/redis/service.conf"
chmod 700 "$SEC"; chmod 600 "$SEC/services/redis/service.env"; rm -f "$SEC/projects/p.conf"
check "security: warnings alone exit 0" secrun "$YARDE" security --static
check "security: summary line reports 0 FAIL" out_has "security: 0 FAIL" secrun "$YARDE" security --static

mkdir -p "$SEC/trash/old-20260101-000000"; : > "$SEC/trash/old-20260101-000000/service.env"
check "security: env files left in trash are noted" out_has "note .*\[trash-cred\].*1 removed" secrun "$YARDE" security --static

# live checks
check "security --live: skipped with a note when the system is down" out_has "live checks skipped" secrun env STUB_SYSTEM=down "$YARDE" security --live
check "security --live: inspect 0.0.0.0 publish is FAIL" out_has "FAIL .*\[inspect-bind\]" secrun env STUB_INSPECT_JSON="$SJ" "$YARDE" security --live
check "security --live: a publish with no host address is FAIL" out_has "FAIL .*\[inspect-bind\]" secrun env STUB_INSPECT_JSON="${SJ//\"hostAddress\":\"0.0.0.0\",/}" "$YARDE" security --live
check "security --live: inspect 127.0.0.1 publish is ok" out_has "ok .*\[inspect-bind\]" secrun env STUB_INSPECT_JSON="${SJ//0.0.0.0/127.0.0.1}" "$YARDE" security --live
check "security --live: uid 0 init process is noted" out_has "note .*\[running-as-root\]" secrun env STUB_INSPECT_JSON="$SJ" "$YARDE" security --live
check "security --live: inspect env leak is noted" out_has "inspect-env-leak" secrun "$YARDE" security --live
check "security --live: all-interface listener is FAIL" out_has "FAIL .*\[exposed-listener\]" secrun env STUB_LSOF_ADDR='*' "$YARDE" security --live
check "security --live: loopback listener is ok" out_has "ok .*\[exposed-listener\] redis: listens on loopback only" secrun env STUB_LSOF_ADDR=127.0.0.1 "$YARDE" security --live
check "security --live: a LAN-address listener is FAIL" out_has "FAIL .*\[exposed-listener\]" secrun env STUB_LSOF_ADDR=192.168.0.7 "$YARDE" security --live
check "security --live: inspect LAN-address publish is FAIL" out_has "FAIL .*\[inspect-bind\]" secrun env STUB_INSPECT_JSON="${SJ//0.0.0.0/192.168.0.7}" "$YARDE" security --live
check "security --live: a missing lsof is a warn, never a silent pass" bash -c '
    out="$(YARDE_HOME="'"$SEC"'" LSOF_BIN=/nonexistent/lsof "'"$YARDE"'" security --live 2>&1)"
    grep -q "warn .*lsof not found" <<<"$out" && ! grep -q "listens on loopback only\|no listener found" <<<"$out"'
check "security --live: no listener is a note" out_has "note .*\[exposed-listener\]" secrun "$YARDE" security --live
check "security --live --json is valid JSON" json_ok "$YARDE" security --live --json

# --- runtime layer, names, repo hygiene ---
check "only lib/runtime_apple.sh knows the runtime binary" bash -c '
    cd "'"$ROOT"'" && ! grep -rlE "CONTAINER_BIN|bin/container" bin lib extension skill | grep -v "^lib/runtime_apple.sh$" | grep -q .'
check "runtime binary: without CONTAINER_BIN the first existing candidate is used" bash -c '
    out="$(env -u CONTAINER_BIN CONTAINER_BIN_CANDIDATES="/nonexistent/a/container:'"$CONTAINER_BIN"'" "'"$YARDE"'" doctor 2>&1)"
    grep -qF "ok    runtime binary:" <<<"$out" && grep -qF "('"$CONTAINER_BIN"')" <<<"$out"'
check "runtime binary: no candidate found fails and names every path checked" bash -c '
    out="$(env -u CONTAINER_BIN CONTAINER_BIN_CANDIDATES="/nonexistent/a/container:/nonexistent/b/container" "'"$YARDE"'" init 2>&1)"; rc=$?
    [ "$rc" -ne 0 ] && grep -qF "/nonexistent/a/container, /nonexistent/b/container" <<<"$out" && grep -q "set CONTAINER_BIN" <<<"$out"'
check "runtime binary: an explicit CONTAINER_BIN wins over the candidates" bash -c '
    out="$(CONTAINER_BIN=/nonexistent/x/container CONTAINER_BIN_CANDIDATES="'"$CONTAINER_BIN"'" "'"$YARDE"'" init 2>&1)"; rc=$?
    [ "$rc" -ne 0 ] && grep -qF "missing at /nonexistent/x/container" <<<"$out"'
check "names: the panel and the host use the names from lib/names.sh" bash -c '
    . "'"$ROOT"'/lib/names.sh"
    grep -q "const HOST = \"$EXT_HOST_NAME\";" "'"$ROOT"'/extension/panel.js" && grep -qF "LOG_TAG = \"$LOG_TAG\"" "'"$ROOT"'/extension/host/yarde_host.py"'
if git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    check "repo: no machine paths in tracked files" bash -c '
        cd "'"$ROOT"'" && ! git ls-files -z --cached --others --exclude-standard | xargs -0 grep -lE "/Users/[A-Za-z]|/home/[a-z]+/" 2>/dev/null | grep -q .'
    check "repo: no env files are tracked" bash -c 'cd "'"$ROOT"'" && ! git ls-files --cached --others --exclude-standard | grep -Eq "(^|/)service\.env$"'
fi

# --- skill install (throwaway HOME) ---
FH="$T/fakehome"; mkdir -p "$FH"
sk() { env HOME="$FH" CODEX_HOME="$FH/.codex" CLAUDE_CONFIG_DIR="$FH/.claude" "$YARDE" skill "$@"; }
check "skill source has name: yarde frontmatter" bash -c 'head -5 "'"$ROOT"'/skill/SKILL.md" | grep -q "^name: yarde$"'
check "skill install links Claude Code and Codex" bash -c '
    env HOME="'"$FH"'" CODEX_HOME="'"$FH"'/.codex" CLAUDE_CONFIG_DIR="'"$FH"'/.claude" "'"$YARDE"'" skill install >/dev/null &&
    [ "$(readlink "'"$FH"'/.claude/skills/yarde")" = "'"$ROOT"'/skill" ] && [ "$(readlink "'"$FH"'/.codex/skills/yarde")" = "'"$ROOT"'/skill" ]'
check "skill install is idempotent" out_has "already installed" sk install
check "skill status reports both" bash -c '[ "$(env HOME="'"$FH"'" CODEX_HOME="'"$FH"'/.codex" CLAUDE_CONFIG_DIR="'"$FH"'/.claude" "'"$YARDE"'" skill status | grep -c "installed (symlink)")" = 2 ]'
check "skill uninstall removes only its own links" bash -c '
    mkdir -p "'"$FH"'/.claude/skills/other" && env HOME="'"$FH"'" CODEX_HOME="'"$FH"'/.codex" CLAUDE_CONFIG_DIR="'"$FH"'/.claude" "'"$YARDE"'" skill uninstall >/dev/null &&
    [ ! -e "'"$FH"'/.claude/skills/yarde" ] && [ ! -e "'"$FH"'/.codex/skills/yarde" ] && [ -d "'"$FH"'/.claude/skills/other" ]'
check "skill install leaves a foreign directory alone" bash -c '
    mkdir -p "'"$FH"'/.claude/skills/yarde" && : > "'"$FH"'/.claude/skills/yarde/mine.md" &&
    env HOME="'"$FH"'" CODEX_HOME="'"$FH"'/.codex" CLAUDE_CONFIG_DIR="'"$FH"'/.claude" "'"$YARDE"'" skill install --claude >/dev/null 2>&1; [ -f "'"$FH"'/.claude/skills/yarde/mine.md" ] && [ ! -L "'"$FH"'/.claude/skills/yarde" ]'
check "skill install --copy writes a copy, uninstall removes it" bash -c '
    env HOME="'"$FH"'" CODEX_HOME="'"$FH"'/.codex" "'"$YARDE"'" skill install --codex --copy >/dev/null && [ -f "'"$FH"'/.codex/skills/yarde/SKILL.md" ] && [ ! -L "'"$FH"'/.codex/skills/yarde" ] &&
    env HOME="'"$FH"'" CODEX_HOME="'"$FH"'/.codex" "'"$YARDE"'" skill uninstall --codex >/dev/null && [ ! -e "'"$FH"'/.codex/skills/yarde" ]'
check "setup creates the data dir and the PATH symlink, and is idempotent" bash -c '
    env HOME="'"$FH"'" YARDE_HOME="'"$FH"'/.yarde" "'"$YARDE"'" setup >/dev/null && env HOME="'"$FH"'" YARDE_HOME="'"$FH"'/.yarde" "'"$YARDE"'" setup >/dev/null &&
    [ "$(readlink "'"$FH"'/.local/bin/yarde")" = "'"$ROOT"'/bin/yarde" ] && [ -d "'"$FH"'/.yarde/services" ]'
check "the symlinked CLI resolves its own code directory" out_has "^redis " env HOME="$FH" "$FH/.local/bin/yarde" catalog
check "setup refuses to replace a foreign ~/.local/bin/yarde" bash -c '
    rm "'"$FH"'/.local/bin/yarde" && : > "'"$FH"'/.local/bin/yarde" && ! env HOME="'"$FH"'" YARDE_HOME="'"$FH"'/.yarde" "'"$YARDE"'" setup >/dev/null 2>&1 && [ ! -L "'"$FH"'/.local/bin/yarde" ]'

# --- Chrome extension: native host (stub runtime; talks to the yarde CLI only) ---
HOSTPY="$ROOT/extension/host/yarde_host.py"
nm() { python3 "$ROOT/tests/nm_client.py" "$HOSTPY" "$@"; }
nm_expr() { local expr="$1"; shift; nm "$@" | python3 -c "import json,sys; r=[json.loads(l) for l in sys.stdin]; sys.exit(0 if ($expr) else 1)"; }
check "extension host: status lists services with state, ports, memory and connect hints" nm_expr \
    "r[0]['ok'] and r[0]['system'] and [s for s in r[0]['services'] if s['name']=='redis'][0]['state']=='running' and [s for s in r[0]['services'] if s['name']=='redis'][0]['mem']==1048576 and [s for s in r[0]['services'] if s['name']=='redis'][0]['connect']==['redis-cli -h 127.0.0.1 -p 6379']" '{"cmd":"status"}'
check "extension host: status exposes only the expected fields (no env)" nm_expr \
    "all(set(s)=={'name','state','health','image','ports','connect','mem','mem_limit','cpu','procs','busy'} for s in r[0]['services'])" '{"cmd":"status"}'
check "extension host: a user-added service appears like any other" nm_expr "any(s['name']=='s2' for s in r[0]['services'])" '{"cmd":"status"}'
check "extension host: down <svc> runs yarde down" nm_expr "r[0]['ok'] and 'redis: stopping' in ' '.join(r[0]['output'])" '{"cmd":"down","service":"redis"}'
check "extension host: up <svc> runs yarde up" nm_expr "r[0]['ok'] and 'redis' in ' '.join(r[0]['output'])" '{"cmd":"up","service":"redis"}'
check "extension host: unknown service is rejected" nm_expr "not r[0]['ok']" '{"cmd":"down","service":"nosuch"}'
check "extension host: path-like service is rejected" nm_expr "not r[0]['ok']" '{"cmd":"up","service":"../redis"}'
check "extension host: reset/rm/exec/remove are not available" nm_expr "not any(x['ok'] for x in r)" \
    '{"cmd":"reset","service":"redis"}' '{"cmd":"rm","service":"redis"}' '{"cmd":"exec","service":"redis"}' '{"cmd":"remove","service":"redis"}'
check "extension host: never references env files, info or the runtime (outside its docstring)" python3 -c "
import ast, sys
t = ast.parse(open(sys.argv[1], encoding='utf-8').read()); doc = ast.get_docstring(t, clean=False)
c = [n.value for n in ast.walk(t) if isinstance(n, ast.Constant) and isinstance(n.value, str) and n.value != doc]
sys.exit(1 if any('service.env' in x or 'service.conf' in x or x in ('info', 'container') for x in c) else 0)" "$HOSTPY"
# watch: values arrive as they are collected. A slow probe (STUB_EXEC_SLEEP) keeps health behind state.
nm_slow() { local expr="$1"; shift; STUB_EXEC_SLEEP=2 nm "$@" | python3 -c "
import json,sys
r=[json.loads(l) for l in sys.stdin]; ev=[m for m in r if m.get('event')=='snapshot']
redis=lambda m: [s for s in m['services'] if s['name']=='redis'][0]
sys.exit(0 if ($expr) else 1)"; }
check "extension host: watch pushes state first (partial), then health and memory" nm_slow \
    "ev and ev[0]['partial'] and redis(ev[0])['state']=='running' and redis(ev[0])['health']=='unknown' and ev[0]['_t']<2.5 and any(not m['partial'] and redis(m)['health']=='healthy' and redis(m)['mem']==1048576 for m in ev)" \
    '{"cmd":"watch"}' sleep:6
check "extension host: no snapshot is pushed after pause" nm_slow \
    "ev and all(m['_t'] <= [x for x in r if x.get('cmd')=='pause'][0]['_t'] + 0.3 for m in ev)" \
    '{"cmd":"watch"}' sleep:2 '{"cmd":"pause"}' sleep:4
check "extension manifest: MV3 side panel, exact permissions, no popup, no host permissions" bash -c '
    python3 -c "
import json,os,sys
root=sys.argv[1]; m=json.load(open(os.path.join(root,\"manifest.json\")))
ok = (m[\"manifest_version\"]==3 and m[\"permissions\"]==[\"nativeMessaging\",\"sidePanel\",\"storage\"]
      and \"host_permissions\" not in m and \"default_popup\" not in m[\"action\"]
      and os.path.isfile(os.path.join(root, m[\"side_panel\"][\"default_path\"]))
      and os.path.isfile(os.path.join(root, m[\"background\"][\"service_worker\"])))
sys.exit(0 if ok else 1)" "'"$ROOT"'/extension"'
check "extension panel opens only loopback URLs from connect hints" bash -c '
    grep -q "const isUrl = loopbackUrl(c);" "'"$ROOT"'/extension/panel.js" && grep -q "u.hostname === \"127.0.0.1\"" "'"$ROOT"'/extension/panel.js"'
check "extension panel loads only files that exist" bash -c '
    cd "'"$ROOT"'/extension" && for f in $(grep -oE "(href|src)=\"[^\"]+\"" panel.html | cut -d\" -f2); do [ -f "$f" ] || exit 1; done'
NM="$T/nm"
check "extension install writes a launcher and a host manifest bound to the extension id" bash -c '
    CHROME_NM_DIR="'"$NM"'" "'"$YARDE"'" extension install >/dev/null &&
    id="$("'"$YARDE"'" extension status | sed -n "s/^extension id: *//p")" &&
    python3 -c "import json,os,sys; m=json.load(open(sys.argv[1])); sys.exit(0 if m[\"allowed_origins\"]==[\"chrome-extension://%s/\" % sys.argv[2]] and m[\"type\"]==\"stdio\" and m[\"path\"]==sys.argv[3] and os.access(m[\"path\"], os.X_OK) else 1)" "'"$NM"'/com.yarde.host.json" "$id" "'"$YARDE_HOME"'/run/yarde-host"'
check "the launcher gives the host this data directory with an empty environment" bash -c '
    env -i CONTAINER_BIN="'"$CONTAINER_BIN"'" LSOF_BIN="'"$LSOF_BIN"'" STUB_SYSTEM=up PATH=/usr/bin:/bin \
        python3 "'"$ROOT"'/tests/nm_client.py" "'"$YARDE_HOME"'/run/yarde-host" "{\"cmd\":\"status\"}" --exec |
        python3 -c "import json,sys; r=json.loads(sys.stdin.readline()); sys.exit(0 if r[\"ok\"] and any(s[\"name\"]==\"s2\" for s in r[\"services\"]) else 1)"'
check "the launcher carries an explicit runtime binary path, so the host needs no environment" bash -c '
    grep -qxF "export CONTAINER_BIN='"'"''"$CONTAINER_BIN"''"'"'" "'"$YARDE_HOME"'/run/yarde-host" &&
    env -i LSOF_BIN="'"$LSOF_BIN"'" STUB_SYSTEM=up PATH=/usr/bin:/bin \
        python3 "'"$ROOT"'/tests/nm_client.py" "'"$YARDE_HOME"'/run/yarde-host" "{\"cmd\":\"status\"}" --exec |
        python3 -c "import json,sys; r=json.loads(sys.stdin.readline()); sys.exit(0 if r[\"ok\"] and any(s[\"name\"]==\"s2\" for s in r[\"services\"]) else 1)"'
check "the launcher does not pin an auto-detected runtime binary path" bash -c '
    env -u CONTAINER_BIN CONTAINER_BIN_CANDIDATES="'"$CONTAINER_BIN"'" CHROME_NM_DIR="'"$NM"'" "'"$YARDE"'" extension install >/dev/null &&
    ! grep -q "CONTAINER_BIN" "'"$YARDE_HOME"'/run/yarde-host"; rc=$?
    CHROME_NM_DIR="'"$NM"'" "'"$YARDE"'" extension install >/dev/null; exit $rc'
check "extension install refuses a relative runtime binary path" bash -c '
    out="$(CONTAINER_BIN=stub/container CHROME_NM_DIR="'"$NM"'" "'"$YARDE"'" extension install 2>&1)"; rc=$?
    [ "$rc" -ne 0 ] && grep -q "must be absolute" <<<"$out"'
check "extension id is derived from the manifest key (32 chars)" bash -c '[ "$("'"$YARDE"'" extension status | sed -n "s/^extension id: *//p" | tr -d "\n" | wc -c | tr -d " ")" = 32 ]'
check "extension uninstall removes the host manifest and the launcher" bash -c '
    CHROME_NM_DIR="'"$NM"'" "'"$YARDE"'" extension uninstall >/dev/null && [ ! -e "'"$NM"'/com.yarde.host.json" ] && [ ! -e "'"$YARDE_HOME"'/run/yarde-host" ]'
check "usage lists the service-definition commands" bash -c 'out="$("'"$YARDE"'" --help)"; for c in "yarde add" "yarde new" "yarde lint" "yarde ports" "yarde remove" "yarde skill" "yarde extension" "yarde stats"; do grep -q "$c" <<<"$out" || exit 1; done'
check "an unknown command prints usage and exits 2" exits 2 "$YARDE" bogus

echo; echo "passed: $PASS  failed: $FAIL   (fixtures left in $T)"
[ "$FAIL" -eq 0 ]

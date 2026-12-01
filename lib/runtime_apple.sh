# runtime_apple.sh — the Apple Container backend. The ONLY file that knows the runtime binary,
# its flags and its JSON shapes. Everything else calls rt_*; a second runtime would be another
# file implementing the same functions (selected by YARDE_RUNTIME in bin/yarde).

CONTAINER_BIN="${CONTAINER_BIN:-/usr/local/bin/container}"

rt_name() { echo "Apple Container"; }
rt_available() { [ -x "$CONTAINER_BIN" ]; }
rt_missing_hint() { echo "container binary missing at $CONTAINER_BIN (install Apple Container)"; }
rt_version() { "$CONTAINER_BIN" --version 2>/dev/null | head -1; }

rt_system_running() { "$CONTAINER_BIN" system status >/dev/null 2>&1; }
rt_system_start() { "$CONTAINER_BIN" system start --enable-kernel-install; }

rt_network_exists() { "$CONTAINER_BIN" network inspect "$1" >/dev/null 2>&1; }
rt_network_create() { "$CONTAINER_BIN" network create "$1" >/dev/null; }

rt_volume_exists() { "$CONTAINER_BIN" volume inspect "$1" >/dev/null 2>&1; }
rt_volume_create() { "$CONTAINER_BIN" volume create "$1" >/dev/null; }
rt_volume_rm() { "$CONTAINER_BIN" volume rm "$1" >/dev/null; }

# Container IDs equal the --name we pass, one per line.
rt_running_names() { "$CONTAINER_BIN" list --quiet 2>/dev/null; }
rt_all_names() { "$CONTAINER_BIN" list --all --quiet 2>/dev/null; }

rt_start() { "$CONTAINER_BIN" start "$1" >/dev/null; }
rt_stop() { "$CONTAINER_BIN" stop "$1" >/dev/null; }
rt_rm() { "$CONTAINER_BIN" rm "$1" >/dev/null; }

# Build the run arguments for the loaded conf into RUN_FLAGS, and CONF_HASH (a hash of them, stored
# as a label so a later conf edit is detectable from inspect alone). Env file contents are not hashed.
rt_build_run() {
    local svc="$1"
    RUN_FLAGS=(run -d --name "$(cname "$svc")" --network "$NETWORK")
    [ -n "$MEMORY" ] && RUN_FLAGS+=(-m "$MEMORY")
    [ -n "$CPUS" ] && RUN_FLAGS+=(-c "$CPUS")
    local p
    for p in $PORTS; do RUN_FLAGS+=(-p "$BIND_ADDR:$p"); done
    local dv
    for dv in $DATA_VOLUMES; do RUN_FLAGS+=(-v "$dv"); done
    local bm src tgt ro
    for bm in $BIND_MOUNTS; do
        ro=""
        case "$bm" in *:ro) ro=",readonly"; bm="${bm%:ro}";; esac
        src="${bm%%:*}"; tgt="${bm#*:}"
        RUN_FLAGS+=(--mount "type=virtiofs,source=${src},target=${tgt}${ro}")
    done
    [ -n "$ENV_FILE" ] && RUN_FLAGS+=(--env-file "$ENV_FILE")
    [ -n "$ENTRYPOINT" ] && RUN_FLAGS+=(--entrypoint "$ENTRYPOINT")
    [ -n "$RUN_AS" ] && RUN_FLAGS+=(--uid "${RUN_AS%%:*}" --gid "${RUN_AS#*:}")
    if [ -n "$EXTRA_FLAGS" ]; then
        # shellcheck disable=SC2206
        RUN_FLAGS+=($EXTRA_FLAGS)
    fi
    RUN_FLAGS+=("$IMAGE")
    if [ -n "$ARGS" ]; then
        # shellcheck disable=SC2206
        RUN_FLAGS+=($ARGS)
    fi
    CONF_HASH="$(printf '%s\n' "${RUN_FLAGS[@]}" | cksum | awk '{print $1}')"
    RUN_FLAGS=("${RUN_FLAGS[@]:0:2}" -l "$CONF_LABEL=$CONF_HASH" "${RUN_FLAGS[@]:2}")
}

# Creates and starts the container (pulling the image first if needed). Pull progress is suppressed
# (it floods an agent's context); errors still reach stderr. A pull that stalls is cut off after
# YARDE_RUN_TIMEOUT seconds (default 900) when `timeout` exists on the host; exit status 124 then.
rt_run() {
    local t=()
    command -v timeout >/dev/null 2>&1 && t=(timeout "${YARDE_RUN_TIMEOUT:-900}")
    "${t[@]+"${t[@]}"}" "$CONTAINER_BIN" "${RUN_FLAGS[0]}" --progress none "${RUN_FLAGS[@]:1}" >/dev/null
}
rt_cmdline() { echo "container ${RUN_FLAGS[*]}"; }

# rt_exec [-t] [-i] <container> <cmd...>
rt_exec() { "$CONTAINER_BIN" exec "$@"; }

# Health probe inside the container, capped at HEALTH_EXEC_TIMEOUT seconds (default 10) so one hung
# exec cannot stall `status`. Without `timeout` on the host it runs uncapped.
rt_probe() {
    local t=()
    command -v timeout >/dev/null 2>&1 && t=(timeout "${HEALTH_EXEC_TIMEOUT:-10}")
    "${t[@]+"${t[@]}"}" "$CONTAINER_BIN" exec "$1" sh -c "$2"
}

# rt_logs [--follow] [-n N] <container>
rt_logs() { "$CONTAINER_BIN" logs "$@"; }

# Runtime-neutral view of one container, as TSV. Never prints env.
#   ok                         (first row: the container could be inspected)
#   label \t key \t value      bind \t hostAddress|- \t hostPort      uid \t N
# Prints nothing when the container cannot be inspected.
rt_inspect_summary() {
    "$CONTAINER_BIN" inspect "$1" 2>/dev/null | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
d = d[0] if isinstance(d, list) and d else d
if not isinstance(d, dict):
    sys.exit(0)
cfg = d.get("configuration") or {}
print("ok")
for k, v in (cfg.get("labels") or {}).items():
    print("label\t%s\t%s" % (k, v))
for p in cfg.get("publishedPorts") or []:
    print("bind\t%s\t%s" % (p.get("hostAddress") or "-", p.get("hostPort", "")))
u = ((cfg.get("initProcess") or {}).get("user") or {}).get("id") or {}
if "uid" in u:
    print("uid\t%s\t" % u["uid"])
' || true
}

# Resource usage of every container whose name starts with $1, as TSV (prefix stripped):
#   name \t memBytes \t memLimitBytes \t cpuUsageUsec \t numProcesses      ("" for an unknown value)
rt_stats() {
    "$CONTAINER_BIN" stats --no-stream --format json 2>/dev/null | PREFIX="$1" python3 -c '
import json, os, sys
try:
    rows = json.load(sys.stdin)
except Exception:
    sys.exit(0)
pre = os.environ["PREFIX"]
f = lambda v: "" if v is None else str(v)
for r in rows if isinstance(rows, list) else []:
    cid = str(r.get("id", ""))
    if cid.startswith(pre):
        print("\t".join([cid[len(pre):], f(r.get("memoryUsageBytes")), f(r.get("memoryLimitBytes")),
                         f(r.get("cpuUsageUsec")), f(r.get("numProcesses"))]))
' || true
}

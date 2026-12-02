# common.sh — shared helpers for the yarde CLI. Sourced by bin/yarde after names.sh and the runtime.
#
# YARDE_DIR  = this code checkout (bin/, lib/, catalog/, extension/, skill/)
# YARDE_HOME = the user's data (services/, projects/, run/, trash/); never inside the code repo.

# lsof lives in /usr/sbin, which a GUI-launched process's PATH does not include — resolve it explicitly.
if [ -z "${LSOF_BIN:-}" ]; then
    if [ -x /usr/sbin/lsof ]; then LSOF_BIN=/usr/sbin/lsof; else LSOF_BIN=lsof; fi
fi

log() { echo "$LOG_TAG $*"; }
err() { echo "$LOG_TAG ERROR: $*" >&2; }
die() { err "$*"; exit 1; }
usage_die() { err "$*"; exit 2; }

cname() { echo "${YARDE_PREFIX}$1"; }

valid_name() { case "$1" in ''|[!a-z0-9]*|*[!a-z0-9_-]*) return 1;; esac; return 0; }

service_dir() { echo "$YARDE_HOME/services/$1"; }

service_defined() { valid_name "$1" && [ -f "$YARDE_HOME/services/$1/service.conf" ]; }

all_services() {
    local d
    for d in "$YARDE_HOME"/services/*/; do
        [ -f "$d/service.conf" ] && basename "$d"
    done
    return 0
}

# Project names become a file name under projects/, so they may not hold a path separator.
valid_project_name() { case "$1" in ''|.*|*[!A-Za-z0-9._-]*) return 1;; esac; return 0; }

project_defined() { valid_project_name "$1" && [ -f "$YARDE_HOME/projects/$1.conf" ]; }

all_projects() {
    local f n
    for f in "$YARDE_HOME"/projects/*.conf; do
        n="$(basename "$f" .conf)"
        [ -f "$f" ] && valid_project_name "$n" && echo "$n"
    done
    return 0
}

# True for 127.0.0.0/8 and ::1 only. A prefix match is not enough: the address goes into a
# publish spec, so it must be nothing but the address.
is_loopback_addr() {
    local re='^127\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$'
    [[ "$1" =~ $re ]] || [ "$1" = "::1" ]
}

# Split a conf value into the array WORDS on blanks WITHOUT pathname expansion: a `*` in ARGS or
# EXTRA_FLAGS must reach the runtime as written, not as the file names of the current directory.
split_words() {
    WORDS=()
    [ -n "$1" ] || return 0
    IFS=$' \t' read -r -a WORDS <<<"$1" || true
}

# True when volume $2 belongs to service $1 (yarde-<service>-<role>).
own_volume() {
    case "$2" in *[!A-Za-z0-9_.-]*) return 1;; esac
    case "$2" in "$YARDE_PREFIX$1"-?*) return 0;; esac
    return 1
}

CONF_KEYS="IMAGE PORTS BIND_ADDR DATA_VOLUMES BIND_MOUNTS MEMORY CPUS ARGS ENTRYPOINT EXTRA_FLAGS RUN_AS HEALTH_CMD HEALTH_TIMEOUT DEPENDS_ON DISABLED CONNECT SEC_WARN"
PROJECT_KEYS="PROJECT_DIR SERVICES RUNTIME NOTES"

# A conf is sourced as bash, and confs are written by agents, so it is checked BEFORE sourcing:
# every line must be blank, a comment, or one of
#   KEY=<integer>     KEY='anything without a single quote'
#   KEY="no backtick, no backslash, and no $ except $SERVICE_DIR/"
# with KEY from the allowed list ($2). Prints one message per bad line; returns 1 if any.
conf_grammar() {
    local file="$1" keys=" $2 " line n=0 key val bad=0 sd='$SERVICE_DIR/'
    local re_blank='^[[:space:]]*(#.*)?$'
    local re_int='^([A-Z_]+)=([0-9]+)[[:space:]]*$'
    local re_sq="^([A-Z_]+)='([^']*)'[[:space:]]*\$"
    local re_dq='^([A-Z_]+)="([^"`\\]*)"[[:space:]]*$'
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        [[ "$line" =~ $re_blank ]] && continue
        if [[ "$line" =~ $re_int ]] || [[ "$line" =~ $re_sq ]]; then
            key="${BASH_REMATCH[1]}"
        elif [[ "$line" =~ $re_dq ]]; then
            key="${BASH_REMATCH[1]}"; val="${BASH_REMATCH[2]}"
            val="${val//"$sd"/}"
            case "$val" in
                *'$'*) echo "line $n: inside double quotes only \$SERVICE_DIR/ may be expanded (use single quotes for a literal \$)"; bad=1; continue;;
            esac
        else
            echo "line $n: must be KEY=\"value\", KEY='value' or KEY=<integer>"; bad=1; continue
        fi
        case "$keys" in
            *" $key "*) ;;
            *) echo "line $n: unknown key $key"; bad=1;;
        esac
    done < "$file"
    return "$bad"
}

# Reset, check, then source a service.conf into the current shell (globals below).
load_conf() {
    local svc="$1" errs
    service_defined "$svc" || die "unknown service: $svc (see: yarde list)"
    IMAGE="" PORTS="" DATA_VOLUMES="" BIND_MOUNTS="" ENV_FILE=""
    MEMORY="" CPUS="" ARGS="" ENTRYPOINT="" HEALTH_CMD="" HEALTH_TIMEOUT=60
    DEPENDS_ON="" EXTRA_FLAGS="" DISABLED="" CONNECT="" RUN_AS="" SEC_WARN=""
    # Host address published ports bind to. Loopback by default; `lint` FAILs anything else.
    BIND_ADDR="127.0.0.1"
    SERVICE_DIR="$(service_dir "$svc")"
    errs="$(conf_grammar "$SERVICE_DIR/service.conf" "$CONF_KEYS")" \
        || die "$svc: service.conf is not loadable: ${errs%%$'\n'*} (see: yarde lint $svc)"
    # shellcheck disable=SC1090,SC1091
    . "$SERVICE_DIR/service.conf"
    [ -n "$IMAGE" ] || die "$svc: service.conf must set IMAGE"
    if [ -f "$SERVICE_DIR/service.env" ]; then ENV_FILE="$SERVICE_DIR/service.env"; fi
}

load_project() {
    local proj="$1" errs
    project_defined "$proj" || die "unknown project: $proj (see: yarde list)"
    PROJECT_DIR="" SERVICES="" RUNTIME="" NOTES=""
    errs="$(conf_grammar "$YARDE_HOME/projects/$proj.conf" "$PROJECT_KEYS")" \
        || die "project $proj: conf is not loadable: ${errs%%$'\n'*}"
    # shellcheck disable=SC1090
    . "$YARDE_HOME/projects/$proj.conf"
}

health_ok() { rt_probe "$(cname "$1")" "$HEALTH_CMD"; }

container_exists() { rt_all_names | grep -qx "$(cname "$1")"; }

# Stop (if running) and remove the container. Volumes are untouched. Returns 1 if there was none.
remove_container() {
    container_exists "$1" || return 1
    if is_running "$1"; then rt_stop "$(cname "$1")"; fi
    rt_rm "$(cname "$1")"
}

# cmd_status takes one listing for all services (RUNNING_CACHED=1); everything else asks afresh,
# because up/down/restart must see the state as it is right now.
RUNNING_CACHED=0 RUNNING_NAMES=""
is_running() {
    if [ "$RUNNING_CACHED" = 1 ]; then
        grep -qx "$(cname "$1")" <<<"$RUNNING_NAMES"
    else
        rt_running_names | grep -qx "$(cname "$1")"
    fi
}

ensure_volume() {
    local vol="$1"
    if ! rt_volume_exists "$vol"; then
        log "creating volume $vol"
        rt_volume_create "$vol"
    fi
}

ensure_network() {
    if ! rt_network_exists "$NETWORK"; then
        log "creating network $NETWORK"
        rt_network_create "$NETWORK"
    fi
}

system_running() { rt_system_running; }

wait_healthy() {
    local svc="$1"
    [ -n "$HEALTH_CMD" ] || return 0
    local deadline=$(( $(date +%s) + HEALTH_TIMEOUT ))
    log "$svc: waiting for health (timeout ${HEALTH_TIMEOUT}s)"
    while [ "$(date +%s)" -lt "$deadline" ]; do
        if health_ok "$svc" >/dev/null 2>&1; then
            log "$svc: healthy"
            return 0
        fi
        sleep 2
    done
    err "$svc: not healthy after ${HEALTH_TIMEOUT}s (check: yarde logs $svc)"
    return 1
}

# "cmd (pid N)" of the process listening on a TCP port, or nothing.
port_owner() {
    "$LSOF_BIN" -nP -iTCP:"$1" -sTCP:LISTEN 2>/dev/null | awk 'NR==2 {print $1 " (pid " $2 ")"}' || true
}

have_lsof() { command -v "$LSOF_BIN" >/dev/null 2>&1; }

# Prints the conf label of an existing container ("-" if it has none, nothing if it cannot be inspected).
container_conf_label() {
    local summary
    summary="$(rt_inspect_summary "$(cname "$1")")"
    [ -n "$summary" ] || return 0
    awk -F'\t' -v k="$CONF_LABEL" '$1=="label" && $2==k {print $3; f=1} END {if (!f) print "-"}' <<<"$summary"
}

# True (0) when the existing container was created from a different conf than the current one.
# Requires load_conf "$svc" to have run. Unknown (no inspect data) counts as "no drift".
conf_drifted() {
    local have
    have="$(container_conf_label "$1")"
    [ -n "$have" ] || return 1
    rt_build_run "$1"
    [ "$have" != "$CONF_HASH" ]
}

warn_drift() {
    conf_drifted "$1" && err "$1: service.conf changed since this container was created -> yarde restart $1"
    return 0
}

# Row printer shared by lint and security:  level \t check \t target \t message
emit_row() { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4"; }

print_rows() {   # print_rows <title> <rows>  -> human table + summary line
    local level check target msg
    while IFS=$'\t' read -r level check target msg; do
        [ -n "$level" ] || continue
        [ "$target" = - ] && target=""
        printf '%-6s%s\n' "$level" "[$check] ${target:+$target: }$msg"
    done <<<"$2"
    echo "$1: $(count_rows FAIL "$2") FAIL, $(count_rows warn "$2") warn"
}

count_rows() { printf '%s\n' "$2" | awk -F'\t' -v l="$1" '$1==l {n++} END {print n+0}'; }

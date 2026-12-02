# lint.sh — `yarde lint`: is a service definition safe and well-formed? Sourced by bin/yarde.
#
# Service definitions are written by agents (`yarde new`, hand edits), so `up` refuses a service
# with any FAIL row. Rows: level \t check \t target \t message (emit_row).

# EXTRA_FLAGS may only carry flags that cannot publish, mount, re-network, rename or elevate.
EXTRA_FLAGS_OK=" --ulimit --workdir --read-only --platform --arch --shm-size --init "

# Host ports declared by every service except $1, one per line.
other_host_ports() {
    local o p
    for o in $(all_services); do
        [ "$o" = "$1" ] && continue
        ( load_conf "$o" 2>/dev/null && for p in $PORTS; do echo "${p%%:*}"; done ) || true
    done
}

# Prints lint rows for one service. Run it in a subshell/command substitution: it load_confs.
lint_service() {
    local svc="$1" dir f errs line
    dir="$(service_dir "$svc")"; f="$dir/service.conf"
    if ! valid_name "$svc"; then
        emit_row FAIL name "$svc" "service name must match [a-z0-9][a-z0-9_-]*"; return 0
    fi
    [ -f "$f" ] || { emit_row FAIL syntax "$svc" "no service.conf"; return 0; }
    if ! errs="$(conf_grammar "$f" "$CONF_KEYS")"; then
        while IFS= read -r line; do emit_row FAIL syntax "$svc" "$line"; done <<<"$errs"
        return 0
    fi
    if ! ( load_conf "$svc" ) >/dev/null 2>&1; then
        emit_row FAIL image "$svc" "service.conf must set IMAGE"; return 0
    fi
    load_conf "$svc"
    emit_row ok syntax "$svc" "service.conf parses"

    # image
    local img tag=""
    img="${IMAGE##*/}"
    case "$img" in *:*) tag="${img##*:}";; esac
    case "$IMAGE" in
        [!A-Za-z0-9]*) emit_row FAIL image "$svc" "IMAGE must start with a letter or digit (a leading '-' would be read as a runtime flag)";;
        *[!A-Za-z0-9._/:@-]*) emit_row FAIL image "$svc" "IMAGE has characters outside [A-Za-z0-9._/:@-]";;
        *)  if [ -z "$tag" ] && [ "${IMAGE#*@}" = "$IMAGE" ]; then
                emit_row FAIL image "$svc" "IMAGE has no tag; pin a version"
            elif [ "$tag" = latest ]; then
                emit_row warn image "$svc" "IMAGE uses :latest; pin a version"
            else
                emit_row ok image "$svc" "image pinned"
            fi;;
    esac

    # ports
    local p hp others seen="" bad=0
    others="$(other_host_ports "$svc")"
    for p in $PORTS; do
        case "$p" in
            *[!0-9:]*|*:*:*|:*|*:|[!0-9]*) emit_row FAIL ports "$svc" "PORTS entry '$p' is not HOST:CONTAINER"; bad=1; continue;;
            *:*) ;;
            *) emit_row FAIL ports "$svc" "PORTS entry '$p' is not HOST:CONTAINER"; bad=1; continue;;
        esac
        hp="${p%%:*}"
        if [ "$hp" -lt 1 ] || [ "$hp" -gt 65535 ]; then emit_row FAIL ports "$svc" "host port $hp out of range"; bad=1; fi
        case " $seen " in *" $hp "*) emit_row FAIL ports "$svc" "host port $hp declared twice"; bad=1;; esac
        seen="$seen $hp"
        if grep -qx "$hp" <<<"$others"; then
            emit_row FAIL ports "$svc" "host port $hp is already declared by another service (see: yarde ports)"; bad=1
        fi
    done
    if ! is_loopback_addr "$BIND_ADDR"; then
        emit_row FAIL ports "$svc" "BIND_ADDR=$BIND_ADDR publishes beyond loopback (must be 127.0.0.1)"; bad=1
    fi
    [ "$bad" = 0 ] && emit_row ok ports "$svc" "ports ${PORTS:-(none)} on $BIND_ADDR"

    # health / connect: no credentials, and $ must reach the container's shell unexpanded
    if [ -n "$HEALTH_CMD" ]; then
        if printf '%s' "$HEALTH_CMD" | grep -Eq '(^|[[:space:]])(-p[[:space:]]*[^[:space:]]|--password)'; then
            emit_row FAIL health "$svc" "HEALTH_CMD embeds a password argument (use the container's own env, single-quoted)"
        else
            emit_row ok health "$svc" "HEALTH_CMD carries no password argument"
        fi
    else
        emit_row warn health "$svc" "no HEALTH_CMD: 'up' cannot tell when the service is ready"
    fi
    if [ -n "$CONNECT" ]; then
        if printf '%s' "$CONNECT" | grep -Eq '://[^/@[:space:]]+:[^/@[:space:]]+@'; then
            emit_row FAIL connect "$svc" "CONNECT embeds user:password@ (connection hints must not hold passwords)"
        elif printf '%s' "$CONNECT" | grep -Eq '(@|//|-h[[:space:]]*)localhost'; then
            emit_row FAIL connect "$svc" "CONNECT uses localhost (ports are published on 127.0.0.1 only)"
        else
            emit_row ok connect "$svc" "CONNECT holds no password and uses 127.0.0.1"
        fi
    fi

    # mounts and volumes stay inside this service
    local bm src tgt real realdir dv vol
    realdir="$(cd -P "$dir" 2>/dev/null && pwd -P)"
    for bm in $BIND_MOUNTS; do
        # The entry is spliced into a comma-separated --mount spec: a comma would add a field
        # (a second source=, for instance) that the checks below never see.
        case "$bm" in *,*) emit_row FAIL mounts "$svc" "bind mount entry contains ','"; continue;; esac
        src="${bm%%:*}"
        case "$src" in
            "$dir"/*) ;;
            *) emit_row FAIL mounts "$svc" "bind mount source $src is outside \$SERVICE_DIR"; continue;;
        esac
        case "$src" in *..*) emit_row FAIL mounts "$svc" "bind mount source contains '..'"; continue;; esac
        tgt="${bm#*:}"; tgt="${tgt%:ro}"
        case "$tgt" in
            /*:*|[!/]*|'') emit_row FAIL mounts "$svc" "bind mount '${bm#"$dir"/}' is not \$SERVICE_DIR/<dir>:/target[:ro]"; continue;;
        esac
        if [ -d "$src" ]; then
            # A symlink inside the service directory must not smuggle a host path into the container.
            real="$(cd -P "$src" 2>/dev/null && pwd -P)"
            case "$real" in
                "$realdir"/*) ;;
                *) emit_row FAIL mounts "$svc" "bind mount source ${src#"$dir"/} resolves outside \$SERVICE_DIR (symlink)"; continue;;
            esac
        else
            emit_row FAIL mounts "$svc" "bind mount source is not a directory: ${src#"$dir"/} (single files cannot be mounted)"
        fi
        case "$bm" in *:ro) ;; *) emit_row warn mounts "$svc" "bind mount ${src#"$dir"/} is writable (append :ro)";; esac
    done
    for dv in $DATA_VOLUMES; do
        vol="${dv%%:*}"
        own_volume "$svc" "$vol" \
            || emit_row FAIL volumes "$svc" "volume '$vol' must be named ${YARDE_PREFIX}${svc}-<role> (host paths, other tools' volumes and other services' volumes are not allowed)"
        case "${dv#*:}" in /*) ;; *) emit_row FAIL volumes "$svc" "volume target in '$dv' must be an absolute path";; esac
    done

    # flags
    local tok
    split_words "$EXTRA_FLAGS"
    for tok in "${WORDS[@]+"${WORDS[@]}"}"; do
        case "$tok" in
            -*) case "$EXTRA_FLAGS_OK" in
                    *" ${tok%%=*} "*) ;;
                    *) emit_row FAIL flags "$svc" "EXTRA_FLAGS may not contain $tok (allowed:$EXTRA_FLAGS_OK)";;
                esac;;
        esac
    done
    case "$RUN_AS" in
        '') ;;
        *[!0-9:]*|*:*:*|:*|*:) emit_row FAIL flags "$svc" "RUN_AS must be UID:GID";;
        *:*) ;;
        *) emit_row FAIL flags "$svc" "RUN_AS must be UID:GID";;
    esac
    local dep
    for dep in $DEPENDS_ON; do
        service_defined "$dep" || emit_row FAIL depends "$svc" "DEPENDS_ON names an unknown service '$dep'"
        [ "$dep" = "$svc" ] && emit_row FAIL depends "$svc" "DEPENDS_ON names itself"
    done
    return 0
}

# Used by `up`: prints the FAIL messages (if any) and returns 1.
lint_gate() {
    local svc="$1" rows fails check target msg level
    rows="$(lint_service "$svc")"
    fails="$(awk -F'\t' '$1=="FAIL"' <<<"$rows")"
    [ -z "$fails" ] && return 0
    while IFS=$'\t' read -r level check target msg; do
        err "$svc: lint FAIL [$check] $msg"
    done <<<"$fails"
    err "$svc: not started (fix service.conf, then: yarde lint $svc)"
    return 1
}

cmd_lint() {
    local json=0 targets=() a svc rows=""
    for a in "$@"; do
        case "$a" in
            --json) json=1;;
            -*) usage_die "usage: yarde lint [<svc>...|all] [--json]";;
            *) targets+=("$a");;
        esac
    done
    if [ "${#targets[@]}" = 0 ] || [ "${targets[0]}" = all ]; then
        # shellcheck disable=SC2207
        targets=($(all_services))
    fi
    for svc in "${targets[@]+"${targets[@]}"}"; do
        [ -d "$(service_dir "$svc")" ] || die "unknown service: $svc (see: yarde list)"
        rows="$rows$(lint_service "$svc")"$'\n'
    done
    if [ "$json" = 1 ]; then
        printf '%s' "$rows" | python3 "$YARDE_DIR/lib/json_emit.py" security
    else
        print_rows "lint" "$rows"
    fi
    [ "$(count_rows FAIL "$rows")" = 0 ]
}

# security.sh — checks behind `yarde security`. Sourced by bin/yarde (after common.sh).
#
# Every check prints TSV rows:  level \t check \t target \t message   (level: ok|warn|FAIL|note)
# Policy: local-dev weaknesses (plaintext creds, no auth, :latest, root) are `warn`;
#         real exposure or privilege escalation (0.0.0.0 listeners, privileged flags, readable secrets) is `FAIL`.
# Secret VALUES are never read into output: env files are only matched for key names, confs are only
# pattern-tested, project notes are reported as file:line.

sec_emit() { emit_row "$@"; }

sec_mode() { stat -f '%Lp' "$1" 2>/dev/null || stat -c '%a' "$1" 2>/dev/null || true; }

# ---------- A. static config ----------

sec_service_static() {
    local svc="$1" tag img bm src flagged keys mode rel f lines entry
    if ! ( load_conf "$svc" ) >/dev/null 2>&1; then
        sec_emit FAIL syntax "$svc" "service.conf is not loadable (see: yarde lint $svc)"
        return 0
    fi
    load_conf "$svc"
    [ -n "$DISABLED" ] && return 0

    # image-pin
    img="${IMAGE##*/}"; tag=""
    case "$img" in *:*) tag="${img##*:}";; esac
    if [ -z "$tag" ] || [ "$tag" = latest ]; then
        sec_emit warn image-pin "$svc" "image $IMAGE is a floating tag; pin a version"
    else
        sec_emit ok image-pin "$svc" "image pinned to :$tag"
    fi

    # run-as-root
    flagged=0
    case " $EXTRA_FLAGS " in
        *--privileged*|*--cap-add*|*--virtualization*)
            sec_emit FAIL run-as-root "$svc" "EXTRA_FLAGS grants elevated privileges"; flagged=1;;
    esac
    case "$RUN_AS" in
        0:*) sec_emit warn run-as-root "$svc" "runs as root (RUN_AS=$RUN_AS); acceptable for local dev only"; flagged=1;;
    esac
    [ "$flagged" = 0 ] && sec_emit ok run-as-root "$svc" "no root/privileged settings"

    # mount-scope
    flagged=0
    for bm in $BIND_MOUNTS; do
        src="${bm%%:*}"
        case "$src" in
            "$SERVICE_DIR"/*) ;;
            *) sec_emit FAIL mount-scope "$svc" "bind mount of a path outside the service directory: $src"; flagged=1;;
        esac
        case "$bm" in
            *:ro) ;;
            *) sec_emit warn mount-scope "$svc" "bind mount ${src#"$SERVICE_DIR"/} is writable (use :ro)"; flagged=1;;
        esac
    done
    [ "$flagged" = 0 ] && [ -n "$BIND_MOUNTS" ] && sec_emit ok mount-scope "$svc" "bind mounts are read-only"

    # declared weaknesses: SEC_WARN='check: message; check: message' in service.conf
    while IFS= read -r entry; do
        entry="${entry#"${entry%%[![:space:]]*}"}"
        [ -n "$entry" ] || continue
        case "$entry" in
            *:*) sec_emit warn "${entry%%:*}" "$svc" "${entry#*: }";;
            *) sec_emit warn declared "$svc" "$entry";;
        esac
    done <<<"${SEC_WARN//;/$'\n'}"

    # plaintext-cred + file-perm (env file: key names only)
    if [ -n "$ENV_FILE" ] && [ -f "$ENV_FILE" ]; then
        keys="$(grep -Eio '^[[:space:]]*[A-Za-z0-9_.]*(PASSWORD|PASSWD|AUTH|SECRET|TOKEN)[A-Za-z0-9_.]*[[:space:]]*=' "$ENV_FILE" 2>/dev/null \
            | tr -d ' \t=' | paste -sd, - || true)"
        rel="services/$svc/service.env"
        if [ -n "$keys" ]; then
            sec_emit warn plaintext-cred "$svc" "$rel holds credential keys ($keys) in plaintext"
        fi
        mode="$(sec_mode "$ENV_FILE")"
        if [ "$mode" = 600 ]; then
            sec_emit ok file-perm "$svc" "$rel mode 600"
        elif [ -n "$keys" ]; then
            sec_emit FAIL file-perm "$svc" "$rel mode ${mode:-?} (expected 600)"
        else
            sec_emit warn file-perm "$svc" "$rel mode ${mode:-?} (expected 600)"
        fi
    fi
    if [ -n "$HEALTH_CMD" ] && printf '%s' "$HEALTH_CMD" | grep -Eq '(^|[[:space:]])(-p[[:space:]]*[^[:space:]]|--password)'; then
        sec_emit warn plaintext-cred "$svc" "service.conf HEALTH_CMD appears to embed a password argument"
    fi
    for f in "$SERVICE_DIR"/init/*; do
        [ -f "$f" ] || continue
        lines="$(grep -nEi "IDENTIFIED( WITH [a-z_]+)? BY ['\"]|PASSWORD ['\"]" "$f" 2>/dev/null | cut -d: -f1 | paste -sd, - || true)"
        [ -n "$lines" ] && sec_emit warn plaintext-cred "$svc" "services/$svc/init/$(basename "$f"):$lines embeds literal passwords"
    done

    # ports-bind: every port is published on BIND_ADDR
    if [ -n "$PORTS" ]; then
        if is_loopback_addr "$BIND_ADDR"; then
            sec_emit ok ports-bind "$svc" "ports publish on $BIND_ADDR (loopback)"
        else
            sec_emit FAIL ports-bind "$svc" "BIND_ADDR=$BIND_ADDR publishes ports beyond loopback (expected 127.0.0.1)"
        fi
    fi
    return 0
}

# YARDE_HOME holds generated credentials: only the owner may read it, and it should not be in git.
sec_home_static() {
    local m
    if [ ! -d "$YARDE_HOME" ]; then
        sec_emit note file-perm YARDE_HOME "not created yet ($YARDE_HOME)"
        return 0
    fi
    m="$(sec_mode "$YARDE_HOME")"
    if [ "$m" = 700 ]; then
        sec_emit ok file-perm YARDE_HOME "directory mode 700"
    else
        sec_emit FAIL file-perm YARDE_HOME "directory mode ${m:-?} (expected 700; it holds service credentials)"
    fi
    if git -C "$YARDE_HOME" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
        && [ -n "$(git -C "$YARDE_HOME" ls-files -- 'services/*/service.env' 2>/dev/null)" ]; then
        sec_emit FAIL gitignore YARDE_HOME "service.env files are tracked by git"
    fi
    # `remove` and a rejected `add` move the whole definition to trash/, env file included, and the
    # data volumes (which still accept those passwords) are kept. Count only; yarde deletes nothing.
    local f n=0
    for f in "$YARDE_HOME"/trash/*/service.env; do
        [ -f "$f" ] && n=$((n + 1))
    done
    [ "$n" -gt 0 ] && sec_emit note trash-cred YARDE_HOME "trash/ holds $n removed definition(s) with a service.env; delete them yourself once the data volumes are gone"
    return 0
}

# ---------- B. project notes (file:line only, values never printed) ----------

sec_notes_scan() {
    local f rel lines
    for f in "$YARDE_HOME"/projects/*.conf; do
        [ -f "$f" ] || continue
        rel="projects/$(basename "$f")"
        lines="$(grep -nE '(@|//)localhost' "$f" 2>/dev/null | cut -d: -f1 | paste -sd, - || true)"
        [ -n "$lines" ] && sec_emit warn doc-localhost "$rel:$lines" "localhost connection string (use 127.0.0.1)"
        lines="$(grep -nE "://[A-Za-z0-9_.-]+:[A-Za-z0-9_.!-]+@|(^|[[:space:]])-p[A-Za-z0-9_]{3,}|--password[= ][A-Za-z0-9_]|(PASSWORD|PASSWD|SECRET|TOKEN)[A-Za-z_]*=[A-Za-z0-9_]" "$f" 2>/dev/null \
            | cut -d: -f1 | paste -sd, - || true)"
        [ -n "$lines" ] && sec_emit warn doc-secret "$rel:$lines" "literal credential pattern in project notes"
    done
    return 0
}

sec_static() {
    local svc
    for svc in $(all_services); do sec_service_static "$svc"; done
    sec_home_static
    sec_notes_scan
}

# ---------- C. live runtime ----------

sec_live() {
    local svc p hp lines seen exposed info kind addr port wide uid lsof_ok=1
    if ! system_running; then
        sec_emit note live-checks - "container system not running; live checks skipped (yarde init && yarde up all)"
        return 0
    fi
    if ! have_lsof; then
        lsof_ok=0
        sec_emit warn exposed-listener - "lsof not found ($LSOF_BIN); listener exposure was NOT checked"
    fi
    for svc in $(all_services); do
        ( load_conf "$svc" ) >/dev/null 2>&1 || continue
        load_conf "$svc"
        [ -n "$DISABLED" ] && continue
        is_running "$svc" || { sec_emit note live-checks "$svc" "not running; live checks skipped"; continue; }
        # exposed-listener: what the host actually listens on
        seen=0 exposed=""
        for p in $PORTS; do
            hp="${p%%:*}"
            [ "$lsof_ok" = 1 ] || break
            lines="$("$LSOF_BIN" -nP -iTCP:"$hp" -sTCP:LISTEN 2>/dev/null | awk 'NR>1 {print $9}' || true)"
            [ -n "$lines" ] || continue
            seen=1
            # Anything that is not a loopback address counts: *, 0.0.0.0, [::] and a LAN address alike.
            while IFS= read -r addr; do
                case "$addr" in
                    127.*:*|'[::1]:'*) ;;
                    *) exposed="$exposed $hp"; break;;
                esac
            done <<<"$lines"
        done
        if [ "$lsof_ok" = 0 ]; then
            :
        elif [ -n "$exposed" ]; then
            sec_emit FAIL exposed-listener "$svc" "port(s)$exposed listen beyond loopback (reachable from the network)"
        elif [ "$seen" = 1 ]; then
            sec_emit ok exposed-listener "$svc" "listens on loopback only"
        else
            sec_emit note exposed-listener "$svc" "no listener found on declared ports"
        fi
        # inspect-bind / init uid: runtime-neutral summary, extracted fields only
        info="$(rt_inspect_summary "$(cname "$svc")")"
        wide="" uid="" seen=0
        while IFS=$'\t' read -r kind addr port; do
            case "$kind" in
                bind) seen=1; is_loopback_addr "$addr" || wide="$wide $port";;
                uid) uid="$addr";;
            esac
        done <<<"$info"
        if [ -n "$wide" ]; then
            sec_emit FAIL inspect-bind "$svc" "published beyond loopback for port(s)$wide (expected 127.0.0.1)"
        elif [ "$seen" = 1 ]; then
            sec_emit ok inspect-bind "$svc" "published ports bound to loopback"
        fi
        [ "$uid" = 0 ] && sec_emit note running-as-root "$svc" "container init process runs as uid 0 (image may drop privileges)"
    done
    sec_emit note inspect-env-leak - "the runtime's inspect command prints container env (incl. credentials) in plaintext to local users"
    return 0
}

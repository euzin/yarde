# catalog.sh — `yarde catalog|add|new|ports|remove`: creating and removing service definitions.
# Sourced by bin/yarde. Templates live in $YARDE_DIR/catalog/<tpl>/; `add` copies one into
# $YARDE_HOME/services/<name>/ and generates its credentials there (never in the code repo).

catalog_field() { sed -n "s/^$2=[\"']\\(.*\\)[\"']\$/\\1/p" "$YARDE_DIR/catalog/$1/service.conf" | head -1; }

all_templates() {
    local d
    for d in "$YARDE_DIR"/catalog/*/; do
        [ -f "$d/service.conf" ] && basename "$d"
    done
    return 0
}

cmd_catalog() {
    local json=0 tpl
    case "${1:-}" in
        --json) json=1;;
        '') ;;
        *) usage_die "usage: yarde catalog [--json]";;
    esac
    if [ "$json" = 1 ]; then
        for tpl in $(all_templates); do
            printf '%s\t%s\t%s\n' "$tpl" "$(catalog_field "$tpl" IMAGE)" "$(catalog_field "$tpl" PORTS)"
        done | python3 "$YARDE_DIR/lib/json_emit.py" catalog
        return 0
    fi
    printf '%-14s %-52s %s\n' "TEMPLATE" "IMAGE" "PORTS"
    for tpl in $(all_templates); do
        printf '%-14s %-52s %s\n' "$tpl" "$(catalog_field "$tpl" IMAGE)" "$(catalog_field "$tpl" PORTS)"
    done
    echo "add one: yarde add <name> [--from <template>] [--port HOST:CONTAINER]"
    echo "anything else: yarde new <name> --image <image:tag> --port auto:<container port> ..."
}

# Host ports every existing service declares, space-separated.
declared_host_ports() { other_host_ports "" | tr '\n' ' '; }

ensure_home() {
    mkdir -p "$YARDE_HOME/services" "$YARDE_HOME/projects"
    chmod 700 "$YARDE_HOME"
}

# Lint a freshly created definition; on FAIL move it aside (nothing is deleted) and exit 1.
finish_new() {
    local name="$1" rows aside
    rows="$(lint_service "$name")"
    if [ "$(count_rows FAIL "$rows")" != 0 ]; then
        print_rows "lint" "$rows" >&2
        aside="$YARDE_HOME/trash/$name-rejected-$(date +%Y%m%d-%H%M%S)"
        mkdir -p "$YARDE_HOME/trash"
        mv "$(service_dir "$name")" "$aside"
        die "$name: definition failed lint and was not added (kept for inspection: $aside)"
    fi
    load_conf "$name"
    log "$name: added ($IMAGE, ports ${PORTS:--})"
    [ -n "$ENV_FILE" ] && log "$name: environment written to $ENV_FILE (mode 600; generated passwords are not printed)"
    log "next: yarde up --dry-run $name && yarde up $name"
}

cmd_add() {
    local u='usage: yarde add <name> [--from <template>] [--port HOST:CONTAINER|auto:CONTAINER]... [--dry-run]'
    local name="" tpl="" dry=0 ports=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --dry-run) dry=1;;
            --from) [ $# -ge 2 ] || usage_die "$u"; tpl="$2"; shift;;
            --port) [ $# -ge 2 ] || usage_die "$u"; ports+=(--port "$2"); shift;;
            -*) usage_die "$u";;
            *) [ -z "$name" ] || usage_die "$u"; name="$1";;
        esac
        shift
    done
    [ -n "$name" ] || usage_die "$u"
    valid_name "$name" || usage_die "invalid service name '$name' (allowed: a-z 0-9 _ -, starting with a letter or digit)"
    [ -n "$tpl" ] || tpl="$name"
    valid_name "$tpl" && [ -f "$YARDE_DIR/catalog/$tpl/service.conf" ] \
        || die "no template '$tpl' (see: yarde catalog). For an image outside the catalog use: yarde new"
    [ -e "$(service_dir "$name")" ] && die "$name already exists ($(service_dir "$name"))"
    if [ "$dry" = 1 ]; then
        log "$name: [dry-run] would create $(service_dir "$name") from template $tpl"
        log "$name: [dry-run] image $(catalog_field "$tpl" IMAGE), template ports $(catalog_field "$tpl" PORTS)${ports[*]:+, overrides: ${ports[*]}}"
        return 0
    fi
    ensure_home
    python3 "$YARDE_DIR/lib/scaffold.py" add "$YARDE_DIR/catalog/$tpl" "$(service_dir "$name")" "$name" \
        --used "$(declared_host_ports)" "${ports[@]+"${ports[@]}"}" || exit 1
    finish_new "$name"
}

cmd_new() {
    local u='usage: yarde new <name> --image I [--port H:C|auto:C]... [--volume ROLE:/path]... [--env K=V]... [--secret K[:LEN]]...
                 [--health CMD] [--health-timeout S] [--connect HINTS] [--memory 1g] [--cpus N] [--run-as UID:GID]
                 [--args "..."] [--depends-on "a b"]'
    local name="" pass=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --image|--port|--volume|--env|--secret|--health|--health-timeout|--connect|--memory|--cpus|--run-as|--args|--depends-on)
                [ $# -ge 2 ] || usage_die "$1 needs a value"
                pass+=("$1=$2"); shift;;   # --flag=value: a value may itself start with "--"
            -*) usage_die "unknown flag: $1"$'\n'"$u";;
            *) [ -z "$name" ] || usage_die "$u"; name="$1";;
        esac
        shift
    done
    [ -n "$name" ] || usage_die "$u"
    valid_name "$name" || usage_die "invalid service name '$name' (allowed: a-z 0-9 _ -, starting with a letter or digit)"
    [ -e "$(service_dir "$name")" ] && die "$name already exists ($(service_dir "$name"))"
    ensure_home
    python3 "$YARDE_DIR/lib/scaffold.py" new "$(service_dir "$name")" "$name" \
        --used "$(declared_host_ports)" "${pass[@]+"${pass[@]}"}" || exit 1
    finish_new "$name"
}

cmd_ports() {
    local json=0 svc p state owner up=0
    case "${1:-}" in
        --json) json=1;;
        '') ;;
        *) usage_die "usage: yarde ports [--json]";;
    esac
    system_running && up=1
    have_lsof || err "lsof not found ($LSOF_BIN); the LISTENER column is empty"
    {
        for svc in $(all_services); do
            (
                load_conf "$svc"
                if [ "$up" = 0 ]; then state="unknown"; elif is_running "$svc"; then state="running"; else state="stopped"; fi
                for p in $PORTS; do
                    owner="$(port_owner "${p%%:*}")"
                    printf '%s\t%s\t%s\t%s\t%s\n' "$svc" "${p%%:*}" "${p#*:}" "$state" "${owner:--}"
                done
            )
        done
    } | sort -t$'\t' -k2,2n | if [ "$json" = 1 ]; then
        python3 "$YARDE_DIR/lib/json_emit.py" ports
    else
        printf '%-8s %-10s %-14s %-9s %s\n' "HOST" "CONTAINER" "SERVICE" "STATE" "LISTENER"
        awk -F'\t' '{printf "%-8s %-10s %-14s %-9s %s\n", $2, $3, $1, $4, $5}'
    fi
}

cmd_remove() {
    [ $# -eq 1 ] || usage_die "usage: yarde remove <svc>"
    local svc="$1" proj dest users=""
    load_conf "$svc"
    system_running || die "container system is not running, so it cannot be checked that $svc has no container. Run: yarde init"
    container_exists "$svc" && die "$svc still has a container. Run 'yarde rm $svc' first (data volumes are kept)"
    local volumes="$DATA_VOLUMES"
    for proj in $(all_projects); do
        load_project "$proj"
        case " $SERVICES " in *" $svc "*) users="$users $proj";; esac
    done
    [ -z "$users" ] || die "$svc is used by project(s):$users — re-register them first"
    dest="$YARDE_HOME/trash/$svc-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$YARDE_HOME/trash"
    mv "$(service_dir "$svc")" "$dest"
    log "$svc: definition moved to $dest"
    [ -n "$volumes" ] && log "$svc: data volumes were NOT touched: $volumes"
    return 0
}

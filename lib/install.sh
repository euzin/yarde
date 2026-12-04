# install.sh — `yarde setup|skill|extension`: wiring yarde into the host (PATH, agent skills, Chrome).
# Sourced by bin/yarde. Every install is a symlink or one small generated file, and every uninstall
# removes only what the matching install created.

# True when $1 is a symlink that resolves to $2.
links_to() { [ -L "$1" ] && [ "$(readlink "$1")" = "$2" ]; }

cmd_setup() {
    [ $# -eq 0 ] || usage_die "usage: yarde setup"
    ensure_home
    log "data directory: $YARDE_HOME (mode 700)"
    local link="$HOME/.local/bin/yarde" target="$YARDE_DIR/bin/yarde"
    mkdir -p "$HOME/.local/bin"
    if links_to "$link" "$target"; then
        log "PATH symlink: already in place ($link)"
    elif [ -e "$link" ] || [ -L "$link" ]; then
        die "$link exists and is not this yarde; remove it yourself if it should be replaced"
    else
        ln -s "$target" "$link"
        log "PATH symlink: $link -> $target"
    fi
    case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) log "note: ~/.local/bin is not on PATH";; esac
    log "next: yarde init && yarde skill install && yarde catalog"
}

# ---------- agent skills ----------

skill_targets() {   # prints "label<TAB>path" for each selected agent
    [ "$1" = 1 ] && printf 'claude\t%s\n' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/yarde"
    [ "$2" = 1 ] && printf 'codex\t%s\n' "${CODEX_HOME:-$HOME/.codex}/skills/yarde"
    return 0
}

cmd_skill() {
    local u='usage: yarde skill install|uninstall|status [--claude] [--codex] [--copy]'
    local action="${1:-status}" claude=0 codex=0 copy=0 a label path src="$YARDE_DIR/skill"
    [ $# -gt 0 ] && shift
    for a in "$@"; do
        case "$a" in
            --claude) claude=1;;
            --codex) codex=1;;
            --copy) copy=1;;
            *) usage_die "$u";;
        esac
    done
    if [ "$claude$codex" = 00 ]; then claude=1; codex=1; fi
    [ -f "$src/SKILL.md" ] || die "skill source missing: $src/SKILL.md"
    while IFS=$'\t' read -r label path; do
        [ -n "$label" ] || continue
        case "$action" in
            install)
                if links_to "$path" "$src"; then
                    log "$label: already installed ($path)"
                elif [ -e "$path" ] || [ -L "$path" ]; then
                    if [ -f "$path/.yarde-copy" ] && [ "$copy" = 1 ]; then
                        cp "$src/SKILL.md" "$path/SKILL.md"
                        log "$label: copy refreshed ($path)"
                    else
                        err "$label: $path exists and was not installed by yarde; left untouched"
                    fi
                elif [ "$copy" = 1 ]; then
                    mkdir -p "$path"
                    cp "$src/SKILL.md" "$path/SKILL.md"
                    : > "$path/.yarde-copy"
                    log "$label: copied to $path (re-run after editing the skill)"
                else
                    mkdir -p "$(dirname "$path")"
                    ln -s "$src" "$path"
                    log "$label: $path -> $src"
                fi;;
            uninstall)
                if links_to "$path" "$src"; then
                    rm "$path"
                    log "$label: removed $path"
                elif [ -f "$path/.yarde-copy" ]; then
                    rm -f "$path/SKILL.md" "$path/.yarde-copy"
                    rmdir "$path" 2>/dev/null || err "$label: $path has other files; left in place"
                    log "$label: removed copy at $path"
                else
                    log "$label: not installed by yarde ($path)"
                fi;;
            status)
                if links_to "$path" "$src"; then echo "$label: installed (symlink)  $path"
                elif [ -f "$path/.yarde-copy" ]; then echo "$label: installed (copy)     $path"
                elif [ -e "$path" ]; then echo "$label: other content at   $path"
                else echo "$label: not installed        -> yarde skill install --$label"; fi;;
            *) usage_die "$u";;
        esac
    done <<<"$(skill_targets "$claude" "$codex")"
}

# ---------- Chrome extension ----------
# The side panel reaches yarde through a native-messaging host. Chrome starts that host with an
# empty environment, so `install` writes a launcher that sets YARDE_HOME, and a host manifest that
# tells Chrome which extension id may start it. No listening socket is involved.

CHROME_NM_DIR="${CHROME_NM_DIR:-${HOME:-}/Library/Application Support/Google/Chrome/NativeMessagingHosts}"

# Chrome derives an unpacked extension's id from the "key" in its manifest (sha256 of the public key, a-p).
extension_id() {
    python3 - "$YARDE_DIR/extension/manifest.json" <<'PY'
import base64, hashlib, json, sys
key = json.load(open(sys.argv[1], encoding="utf-8"))["key"]
print("".join(chr(ord("a") + int(c, 16)) for c in hashlib.sha256(base64.b64decode(key)).hexdigest()[:32]))
PY
}

cmd_extension() {
    local f="$CHROME_NM_DIR/$EXT_HOST_NAME.json" host="$YARDE_DIR/extension/host/yarde_host.py"
    local launcher="$YARDE_HOME/run/yarde-host" id
    case "${1:-status}" in
        install)
            [ -x "$host" ] || die "host script missing or not executable: $host"
            case "$YARDE_HOME$YARDE_DIR" in *"'"*) die "paths containing a single quote are not supported";; esac
            local rtenv
            rtenv="$(rt_launcher_env)" || die "the runtime binary path must be absolute and must not contain a single quote: $(rt_bin_path)"
            ensure_home
            mkdir -p "$YARDE_HOME/run" "$CHROME_NM_DIR"
            {
                echo '#!/bin/sh'
                echo '# Generated by `yarde extension install`. Chrome starts this with an empty environment.'
                echo "export YARDE_HOME='$YARDE_HOME'"
                [ -z "$rtenv" ] || echo "$rtenv"
                echo "exec /usr/bin/python3 '$host'"
            } > "$launcher"
            chmod 700 "$launcher"
            id="$(extension_id)"
            python3 - "$f" "$EXT_HOST_NAME" "$launcher" "$id" <<'PY'
import json, sys
path, name, host, ext_id = sys.argv[1:5]
json.dump({"name": name, "description": "yarde container status (start/stop only)", "path": host,
           "type": "stdio", "allowed_origins": ["chrome-extension://%s/" % ext_id]},
          open(path, "w", encoding="utf-8"), indent=2)
PY
            log "native host installed: $f"
            log "extension id: $id"
            log "next: chrome://extensions -> Developer mode -> 'Load unpacked' -> $YARDE_DIR/extension"
            ;;
        uninstall)
            if [ -f "$f" ]; then rm -f "$f"; log "native host removed: $f"; else log "native host not installed"; fi
            [ -f "$launcher" ] && rm -f "$launcher"
            log "the extension itself is removed in chrome://extensions"
            ;;
        status)
            echo "extension dir: $YARDE_DIR/extension"
            echo "extension id:  $(extension_id)"
            if [ -f "$f" ]; then echo "native host:   installed ($f)"; else echo "native host:   not installed -> yarde extension install"; fi
            ;;
        *) usage_die "usage: yarde extension [install|uninstall|status]";;
    esac
}

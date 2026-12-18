#!/usr/bin/env bash
# Save management for factorio-splitscreen (#8).
# Canonical worlds live in $COUCH_SAVES_DIR. Each player keeps its own isolated
# write-data/saves/ folder so concurrent client autosaves can never collide; only
# the host's saves are copied back into $COUCH_SAVES_DIR on handover or exit.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/common.sh"

# Return the newest valid save (.zip, excluding .tmp.zip) in $COUCH_SAVES_DIR.
# Picks up manual saves, autosaves (_autosave*.zip), handover saves (_autosave-couch-handover.zip),
# and clean-quit saves (_autosave-couch-quit.zip) automatically.
latest_save() {
    mkdir -p "$COUCH_SAVES_DIR"
    local newest=""
    local newest_mtime=0
    local f mtime

    shopt -s nullglob
    for f in "$COUCH_SAVES_DIR"/*.zip; do
        [[ "$f" == *.tmp.zip ]] && continue
        mtime="$(stat -c '%Y' "$f" 2>/dev/null || stat -f '%m' "$f" 2>/dev/null || echo 0)"
        if (( mtime >= newest_mtime )); then
            newest_mtime="$mtime"
            newest="$f"
        fi
    done
    shopt -u nullglob

    if [[ -n "$newest" ]]; then
        printf '%s\n' "$newest"
        return 0
    fi
    return 1
}

# Create a brand-new Freeplay map in $COUCH_SAVES_DIR without overwriting older saves.
create_new_world() {
    local factorio_bin
    factorio_bin="$(find_factorio_bin)"
    ensure_player_env 1 2

    local stamp
    stamp="$(date +%Y%m%d-%H%M%S)"
    local target="$COUCH_SAVES_DIR/world-${stamp}.zip"

    "$factorio_bin" \
        --config "$COUCH_PLAYERS_DIR/p1/config.ini" \
        --create "$target" >&2

    printf '%s\n' "$target"
}

# Resolve which save to host:
# - "continue": newest save in $COUCH_SAVES_DIR, or create a new world if none exists yet.
# - "new": always create a fresh world.
# - "handover": use _autosave-couch-handover.zip if present, else fall back to latest_save.
resolve_save() {
    local action="${1:-continue}"

    case "$action" in
        new)
            create_new_world
            ;;
        handover)
            local hs="$COUCH_SAVES_DIR/_autosave-couch-handover.zip"
            if [[ -f "$hs" ]]; then
                printf '%s\n' "$hs"
            else
                latest_save || create_new_world
            fi
            ;;
        continue)
            latest_save || create_new_world
            ;;
        *)
            echo "ERROR: Unknown save action: $action (expected: continue|new|handover)" >&2
            return 1
            ;;
    esac
}

# Copy the host player's newest save(s) (handover, quit, or latest autosave)
# atomically into $COUCH_SAVES_DIR. Only ever called for the host player so
# non-host clients can never clobber canonical saves.
sync_host_saves_to_canonical() {
    local host_idx="$1"
    local host_saves="$COUCH_PLAYERS_DIR/p${host_idx}/data/saves"
    mkdir -p "$COUCH_SAVES_DIR"
    [[ -d "$host_saves" ]] || return 0

    local newest=""
    local newest_mtime=0
    local f mtime base
    shopt -s nullglob
    for f in "$host_saves"/*.zip; do
        [[ "$f" == *.tmp.zip ]] && continue
        base="$(basename "$f")"
        # Always preserve explicit handover/quit saves from the host
        if [[ "$base" == "_autosave-couch-handover.zip" || "$base" == "_autosave-couch-quit.zip" ]]; then
            cp "$f" "$COUCH_SAVES_DIR/${base}.tmp" && mv "$COUCH_SAVES_DIR/${base}.tmp" "$COUCH_SAVES_DIR/$base"
        fi
        mtime="$(stat -c '%Y' "$f" 2>/dev/null || stat -f '%m' "$f" 2>/dev/null || echo 0)"
        if (( mtime >= newest_mtime )); then
            newest_mtime="$mtime"
            newest="$f"
        fi
    done
    shopt -u nullglob

    if [[ -n "$newest" ]]; then
        base="$(basename "$newest")"
        if [[ "$newest" != "$COUCH_SAVES_DIR/$base" ]]; then
            cp "$newest" "$COUCH_SAVES_DIR/${base}.tmp" && mv "$COUCH_SAVES_DIR/${base}.tmp" "$COUCH_SAVES_DIR/$base"
        fi
    fi
}

# Allow calling directly from CLI: ./saves.sh [latest|new|continue|handover]
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    cmd="${1:-continue}"
    case "$cmd" in
        latest)   latest_save ;;
        new)      create_new_world ;;
        continue) resolve_save continue ;;
        handover) resolve_save handover ;;
        *)
            echo "Usage: $0 [latest|new|continue|handover]" >&2
            exit 1
            ;;
    esac
fi

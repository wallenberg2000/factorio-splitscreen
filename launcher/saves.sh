#!/usr/bin/env bash
# Save management for factorio-splitscreen (#8).
# Canonical worlds live in $COUCH_SAVES_DIR. Each player keeps its own isolated
# write-data/saves/ folder so concurrent client autosaves can never collide; only
# the host's saves are copied back into $COUCH_SAVES_DIR on handover or exit.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/common.sh"

file_mtime() {
    stat -c '%Y' "$1" 2>/dev/null || stat -f '%m' "$1" 2>/dev/null || echo 0
}

# Return the newest valid save (.zip, excluding .tmp.zip) in $COUCH_SAVES_DIR *and* in
# every player's own saves/ folder. A host's autosaves only reach $COUCH_SAVES_DIR on a
# clean exit; after a crash or a dead battery they are still in players/pN/data/saves/,
# and Continue must not fall back to an older world.
latest_save() {
    mkdir -p "$COUCH_SAVES_DIR"
    local newest=""
    local newest_mtime=0
    local f mtime

    shopt -s nullglob
    for f in "$COUCH_SAVES_DIR"/*.zip "$COUCH_PLAYERS_DIR"/p*/data/saves/*.zip; do
        [[ "$f" == *.tmp.zip ]] && continue
        mtime="$(file_mtime "$f")"
        if (( mtime > newest_mtime )); then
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
# - "continue": newest save in $COUCH_SAVES_DIR or any player's saves/ folder, or a new world if none exists.
# - "new": always create a fresh world.
# - "handover <old_host> <signal_mtime>": the departing host's own handover save (see
#   handover_save), else latest_save.
resolve_save() {
    local action="${1:-continue}"

    case "$action" in
        new)
            create_new_world
            ;;
        handover)
            handover_save "${2:-}" "${3:-0}" || latest_save || create_new_world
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

# Find the handover save written for *this* handover.
#   $1 old_host:     index of the departing host (its saves/ folder is checked first)
#   $2 signal_mtime: mtime of couch-handover-ready.txt (epoch seconds), 0 if unknown
# couch-coop writes the signal file one tick after game.auto_save() has finished, so
# the matching save exists, complete, the moment the signal exists, and its mtime is at
# most a few seconds older than the signal's. Anything older than MAX_AGE seconds
# before the signal is a leftover from an earlier session and is ignored. We read the
# departing host's file directly instead of waiting for sync_host_saves_to_canonical,
# which may still be copying it.
handover_save() {
    local old_host="${1:-}"
    local signal_mtime="${2:-0}"
    local max_age=120
    local name="_autosave-couch-handover.zip"
    local candidates=()
    local f i

    [[ -n "$old_host" ]] && candidates+=("$COUCH_PLAYERS_DIR/p${old_host}/data/saves/$name")
    for (( i=1; i<=3; i++ )); do
        [[ "$i" == "$old_host" ]] && continue
        candidates+=("$COUCH_PLAYERS_DIR/p${i}/data/saves/$name")
    done
    candidates+=("$COUCH_SAVES_DIR/$name")

    for f in "${candidates[@]}"; do
        [[ -f "$f" ]] || continue
        if (( signal_mtime > 0 && $(file_mtime "$f") < signal_mtime - max_age )); then
            echo "[saves] Ignoring stale handover save $f" >&2
            continue
        fi
        printf '%s\n' "$f"
        return 0
    done
    echo "[saves] No fresh handover save found; using the newest save instead." >&2
    return 1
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
        handover) resolve_save handover "${2:-}" "${3:-0}" ;;
        *)
            echo "Usage: $0 [latest|new|continue|handover]" >&2
            exit 1
            ;;
    esac
fi

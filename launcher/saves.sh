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

# Atomic newer-wins link/copy:
#   - Instant no-op if src and dst already share the same inode.
#   - Uses a hard link (0 extra disk space, instant) when on the same filesystem;
#     safe because Factorio writes .tmp.zip and renames (new inode) rather than
#     mutating existing save files in place.
#   - Falls back to atomic cp -p if hard-linking fails (e.g. cross-filesystem).
copy_if_newer() {
    local src="$1"
    local dst="$2"
    [[ -f "$src" ]] || return 0
    [[ "$src" == *.tmp.zip ]] && return 0
    [[ -f "$dst" && "$src" -ef "$dst" ]] && return 0

    local src_m dst_m
    src_m="$(file_mtime "$src")"
    dst_m=0
    [[ -f "$dst" ]] && dst_m="$(file_mtime "$dst")"

    if [[ ! -f "$dst" ]] || (( src_m > dst_m )); then
        mkdir -p "$(dirname "$dst")"
        if ln -f "$src" "${dst}.tmp" 2>/dev/null; then
            mv -f "${dst}.tmp" "$dst"
        else
            rm -f "${dst}.tmp"
            cp -p "$src" "${dst}.tmp" && mv -f "${dst}.tmp" "$dst"
        fi
    fi
}

# Saves that should stay inside split-screen and never clobber normal Factorio's
# saves folder: internal handover/rejoin saves and numbered _autosave1..N slots
# (so solo and co-op autosaves don't overwrite each other). Named/manual saves
# and _autosave-couch-quit.zip DO sync to ~/.factorio/saves/.
skip_vanilla_sync() {
    local base="$1"
    case "$base" in
        _autosave-couch-handover.zip|_autosave-couch-rejoin.zip|_autosave-couch-start.zip) return 0 ;;
        _autosave[0-9]*.zip) return 0 ;;
        *) return 1 ;;
    esac
}

# Record all basenames currently synced between $COUCH_SAVES_DIR and $COUCH_VANILLA_SAVES_DIR
# so deletions made in normal Factorio propagate cleanly instead of coming back as zombies.
record_synced_saves() {
    mkdir -p "$COUCH_STATE_DIR"
    local manifest="$COUCH_STATE_DIR/synced-saves.list"
    local tmp="${manifest}.tmp"
    : > "$tmp"
    local f base
    shopt -s nullglob
    for f in "$COUCH_SAVES_DIR"/*.zip; do
        [[ "$f" == *.tmp.zip ]] && continue
        base="$(basename "$f")"
        skip_vanilla_sync "$base" && continue
        if [[ -f "$COUCH_VANILLA_SAVES_DIR/$base" ]]; then
            printf '%s\n' "$base" >> "$tmp"
        fi
    done
    shopt -u nullglob
    mv -f "$tmp" "$manifest"
}

# --- One quit save per world (#27) -------------------------------------------------------
# The mod always saves as _autosave-couch-quit.zip; it cannot see which file it was loaded
# from. The launcher remembers the world's name in $COUCH_STATE_DIR/world-name (also through
# handovers and rejoins) and gives the quit save that name once the game has closed.
COUCH_QUIT_SUFFIX=" (split screen)"

# Remember which world is being played. Handover/rejoin saves belong to the world that is
# already running, so they leave the name alone; other autosaves get a new, unique name.
remember_world() {
    local base
    base="$(basename "$1" .zip)"
    base="${base%"$COUCH_QUIT_SUFFIX"}"
    mkdir -p "$COUCH_STATE_DIR"
    case "$base" in
        _autosave-couch-handover|_autosave-couch-rejoin)
            [[ -s "$COUCH_STATE_DIR/world-name" ]] && return 0
            base="$(new_world_name)" ;;
        _autosave*|"")
            base="$(new_world_name)" ;;
    esac
    printf '%s\n' "$base" > "$COUCH_STATE_DIR/world-name"
}

# "world-<date>-<time>", with a number added if that name is taken.
new_world_name() {
    local stamp name n=2
    stamp="world-$(date +%Y%m%d-%H%M%S)"
    name="$stamp"
    while [[ -e "$COUCH_SAVES_DIR/$name.zip" || -e "$COUCH_SAVES_DIR/$name$COUCH_QUIT_SUFFIX.zip" ]]; do
        name="$stamp-$n"; n=$(( n + 1 ))
    done
    printf '%s\n' "$name"
}

# Rename quit saves that are still called _autosave-couch-quit.zip in a player's folder to
# "<world> (split screen).zip". Must run after the game closed and before any sync. A file
# that is only a copy of the shared one (from before this rule) is left alone. Also runs at
# launch, so a crash between saving and renaming loses nothing.
name_quit_saves() {
    local quit="_autosave-couch-quit.zip" old f world
    old="$COUCH_SAVES_DIR/$quit"
    for f in "$COUCH_PLAYERS_DIR"/p*/data/saves/"$quit"; do
        [[ -f "$f" ]] || continue
        if [[ -f "$old" ]]; then
            [[ "$f" -ef "$old" ]] && continue
            (( $(file_mtime "$f") > $(file_mtime "$old") )) || continue
        fi
        world="$(cat "$COUCH_STATE_DIR/world-name" 2>/dev/null || true)"
        [[ -n "$world" ]] || world="$(new_world_name)"
        mv -f "$f" "$(dirname "$f")/$world$COUCH_QUIT_SUFFIX.zip"
        echo "[saves] Quit save is now \"$world$COUCH_QUIT_SUFFIX\"." >&2
    done
}

# Non-destructive merge before launching any split-screen client:
#   1. Propagate deletions of previously synced saves removed from normal Factorio
#      (never deletes from ~/.factorio/saves/ itself).
#   2. Pull any newer saves from players/p*/data/saves/ into $COUCH_SAVES_DIR.
#   3. Merge newer named/quit saves both ways with normal Factorio ($COUCH_VANILLA_SAVES_DIR).
#   4. Hard-link (or copy) $COUCH_SAVES_DIR into each player's isolated saves/ folder so
#      every player sees the same full save list in-game with 0 extra disk space.
sync_saves_before_launch() {
    local player_count="${1:-2}"
    mkdir -p "$COUCH_SAVES_DIR" "$COUCH_STATE_DIR"
    name_quit_saves
    local f base i
    local manifest="$COUCH_STATE_DIR/synced-saves.list"

    # 1. Propagate deletions from normal Factorio (prevents deleted saves returning as zombies)
    if [[ "$COUCH_SYNC_VANILLA_SAVES" == "1" && -d "$COUCH_VANILLA_SAVES_DIR" && -f "$manifest" ]]; then
        local manifest_mtime
        manifest_mtime="$(file_mtime "$manifest")"
        while IFS= read -r base; do
            [[ -n "$base" ]] || continue
            skip_vanilla_sync "$base" && continue
            if [[ ! -f "$COUCH_VANILLA_SAVES_DIR/$base" ]]; then
                # Only remove if the split-screen copy was not modified after the last sync
                if [[ -f "$COUCH_SAVES_DIR/$base" ]] && (( $(file_mtime "$COUCH_SAVES_DIR/$base") <= manifest_mtime )); then
                    rm -f "$COUCH_SAVES_DIR/$base"
                    # p* and not just two: an old p3 folder must not bring the save back.
                    rm -f "$COUCH_PLAYERS_DIR"/p*/data/saves/"$base"
                fi
            fi
        done < "$manifest"
    fi

    shopt -s nullglob
    # 2. Recover any newer saves from player folders (e.g. after a crash)
    for f in "$COUCH_PLAYERS_DIR"/p*/data/saves/*.zip; do
        [[ "$f" == *.tmp.zip ]] && continue
        base="$(basename "$f")"
        copy_if_newer "$f" "$COUCH_SAVES_DIR/$base"
    done

    # 3. Bidirectional newer-wins merge with normal single-player Factorio saves
    if [[ "$COUCH_SYNC_VANILLA_SAVES" == "1" && -d "$COUCH_VANILLA_SAVES_DIR" ]]; then
        for f in "$COUCH_VANILLA_SAVES_DIR"/*.zip; do
            [[ "$f" == *.tmp.zip ]] && continue
            base="$(basename "$f")"
            skip_vanilla_sync "$base" && continue
            copy_if_newer "$f" "$COUCH_SAVES_DIR/$base"
        done
        for f in "$COUCH_SAVES_DIR"/*.zip; do
            [[ "$f" == *.tmp.zip ]] && continue
            base="$(basename "$f")"
            skip_vanilla_sync "$base" && continue
            copy_if_newer "$f" "$COUCH_VANILLA_SAVES_DIR/$base"
        done
        record_synced_saves
    fi

    # 4. Mirror into each player's isolated saves/ folder (hard-linked when on same fs)
    for (( i=1; i<=player_count; i++ )); do
        local p_saves="$COUCH_PLAYERS_DIR/p${i}/data/saves"
        mkdir -p "$p_saves"
        for f in "$COUCH_SAVES_DIR"/*.zip; do
            [[ "$f" == *.tmp.zip ]] && continue
            base="$(basename "$f")"
            copy_if_newer "$f" "$p_saves/$base"
        done
    done
    shopt -u nullglob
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
    ensure_player_env 1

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
# - "rejoin <host> <signal_mtime>": the same for the save made when a controller came back.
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
        rejoin)
            handover_save "${2:-}" "${3:-0}" _autosave-couch-rejoin.zip || latest_save || create_new_world
            ;;
        continue)
            latest_save || create_new_world
            ;;
        *)
            echo "ERROR: Unknown save action: $action (expected: continue|new|handover|rejoin)" >&2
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
    local name="${3:-_autosave-couch-handover.zip}"
    local max_age=120
    local candidates=()
    local f i

    [[ -n "$old_host" ]] && candidates+=("$COUCH_PLAYERS_DIR/p${old_host}/data/saves/$name")
    for i in 1 2; do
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

# Copy all newer saves written by the host player (manual saves, quit/handover saves,
# and autosaves) atomically into $COUCH_SAVES_DIR — and into normal Factorio's saves
# folder ($COUCH_VANILLA_SAVES_DIR) when enabled. Only ever called for the host player
# so non-host clients can never clobber canonical saves.
sync_host_saves_to_canonical() {
    local host_idx="$1"
    local host_saves="$COUCH_PLAYERS_DIR/p${host_idx}/data/saves"
    mkdir -p "$COUCH_SAVES_DIR"
    [[ -d "$host_saves" ]] || return 0
    name_quit_saves

    local f base
    shopt -s nullglob
    for f in "$host_saves"/*.zip; do
        [[ "$f" == *.tmp.zip ]] && continue
        base="$(basename "$f")"
        copy_if_newer "$f" "$COUCH_SAVES_DIR/$base"
        if [[ "$COUCH_SYNC_VANILLA_SAVES" == "1" && -d "$COUCH_VANILLA_SAVES_DIR" ]]; then
            skip_vanilla_sync "$base" || copy_if_newer "$f" "$COUCH_VANILLA_SAVES_DIR/$base"
        fi
    done
    shopt -u nullglob

    if [[ "$COUCH_SYNC_VANILLA_SAVES" == "1" && -d "$COUCH_VANILLA_SAVES_DIR" ]]; then
        record_synced_saves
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

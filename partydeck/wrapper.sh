#!/usr/bin/env bash
# PartyDeck per-instance wrapper for Factorio (#3, #4, #10).
# Invoked by PartyDeck inside gamescope + bubblewrap:
#   wrapper.sh <INSTANCENUM> <INSTANCECOUNT> <WIDTH> <HEIGHT> <PROFILE> <GAMEDIR>
#
# - Instance 0 -> Player 1 (hosts latest save, or a new world if one-shot flag is set)
# - Instance 1..2 -> Players 2..3 (wait for host, join 127.0.0.1)
# - Re-enforces seamless borderless fullscreen (inside gamescope), controller mode,
#   and resolution-aware UI scale on EVERY launch so in-game settings cannot break borders.
# - Supports in-place host handover (#10) and clean Save & Quit (#8) inside PartyDeck:
#   when Player 1 triggers Leave, P1 exits after saving _autosave-couch-handover.zip
#   (KWin auto-retiles remaining players), P2 restarts in-place as --host, and P3 reconnects.

set -euo pipefail

INSTANCE_NUM="${1:-0}"
INSTANCE_COUNT="${2:-2}"
TILE_WIDTH="${3:-1920}"
TILE_HEIGHT="${4:-540}"
PROFILE_NAME="${5:-p1}"
GAME_DIR="${6:-}"

PLAYER_IDX=$(( INSTANCE_NUM + 1 ))

# Steam's Gaming Mode makes SDL ignore real controllers and open Steam's on-screen keyboard
# (which starts a fresh Steam in this player's home folder). PartyDeck gives this player
# their real controller, so drop both (gaming-mode.sh does this too).
unset SDL_GAMECONTROLLER_IGNORE_DEVICES SDL_ENABLE_STEAM_SCREEN_KEYBOARD SteamDeck

# Inside PartyDeck's bubblewrap, $HOME is rewritten to the profile's home dir.
# Locate the real ~/factorio-splitscreen folder cleanly.
REAL_USER="${USER:-$(id -un)}"
REAL_HOME="$(getent passwd "$REAL_USER" 2>/dev/null | cut -d: -f6 || echo "/home/$REAL_USER")"
export COUCH_HOME="${COUCH_HOME:-$REAL_HOME/factorio-splitscreen}"

CURRENT_DIR="$COUCH_HOME/current"
if [[ -d "$CURRENT_DIR/launcher" ]]; then
    LAUNCHER_DIR="$CURRENT_DIR/launcher"
else
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    LAUNCHER_DIR="$(cd "$SCRIPT_DIR/../launcher" && pwd)"
fi

# Auto-select UI scale purely from actual gamescope tile width (covers both 1080p and 4K,
# as well as both top/bottom 1920x540 and side-by-side 960x1080):
#   >= 1280 px wide (1920x540, 1920x1080, 3840x1080) -> 1.0 (100% UI scale)
#   <  1280 px wide (960x540, 960x1080)              -> 0.75 (75% UI scale)
if (( TILE_WIDTH >= 1280 )); then
    export COUCH_UI_SCALE="1.0"
else
    export COUCH_UI_SCALE="0.75"
fi

# Always enforce fullscreen inside gamescope so there are zero borders/titlebars.
export COUCH_FULLSCREEN="true"

# shellcheck disable=SC1091
source "$LAUNCHER_DIR/common.sh"
# shellcheck disable=SC1091
source "$LAUNCHER_DIR/saves.sh"

# Prefer Factorio binary inside PartyDeck's $GAME_DIR if present, else auto-discover.
if [[ -n "$GAME_DIR" && -x "$GAME_DIR/bin/x64/factorio" ]]; then
    FACTORIO_BIN="$GAME_DIR/bin/x64/factorio"
else
    FACTORIO_BIN="$(find_factorio_bin)"
fi

ensure_player_env "$PLAYER_IDX" "$INSTANCE_COUNT"

CFG_FILE="$COUCH_PLAYERS_DIR/p${PLAYER_IDX}/config.ini"
SERVER_SETTINGS="$LAUNCHER_DIR/server-settings.json"
NEXT_ACTION_FILE="$COUCH_STATE_DIR/next-action"

echo "[partydeck-wrapper] player=$PLAYER_IDX/$INSTANCE_COUNT tile=${TILE_WIDTH}x${TILE_HEIGHT} profile=$PROFILE_NAME"

# Each running wrapper keeps a marker file so the others know who is still playing.
# After a host handover the new host is the lowest-numbered player still running (not
# simply "old host + 1", which breaks when that player has already left).
ALIVE_FILE="$COUCH_STATE_DIR/alive-p${PLAYER_IDX}"
if (( PLAYER_IDX == 1 )); then
    # Player 1 starts first (PartyDeck pauses between starts): clear markers left
    # behind by a crashed earlier session.
    rm -f "$COUCH_STATE_DIR"/alive-p*
    # The session watcher compares this with the number of plugged-in controllers.
    printf '%s\n' "$INSTANCE_COUNT" > "$COUCH_STATE_DIR/session-players"
fi
touch "$ALIVE_FILE"

next_host_after() {
    local old_host="$1"
    local i
    for (( i=1; i<=INSTANCE_COUNT; i++ )); do
        (( i == old_host )) && continue
        if [[ -f "$COUCH_STATE_DIR/alive-p${i}" ]]; then
            printf '%s\n' "$i"
            return 0
        fi
    done
    printf '%s\n' "$PLAYER_IDX"
}

GAME_PID=""
cleanup() {
    rm -f "$ALIVE_FILE"
    if [[ -n "$GAME_PID" ]] && kill -0 "$GAME_PID" 2>/dev/null; then
        kill "$GAME_PID" 2>/dev/null || true
        wait "$GAME_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT INT TERM

wait_for_host_log() {
    local host_log="$1"
    local elapsed=0
    while (( elapsed < 80 )); do
        if [[ -f "$host_log" ]] && grep -q "Hosting game at" "$host_log" 2>/dev/null; then
            return 0
        fi
        sleep 0.5
        elapsed=$(( elapsed + 1 ))
    done
    return 1
}

CURRENT_HOST=1
IS_HANDOVER=0
OLD_HOST=""
HANDOVER_SIG_MTIME=0

while true; do
    HOST_OUT="$COUCH_PLAYERS_DIR/p${CURRENT_HOST}/data/script-output"
    HOST_LOG="$COUCH_PLAYERS_DIR/p${CURRENT_HOST}/data/factorio-current.log"
    HANDOVER_SIG="$HOST_OUT/couch-handover-ready.txt"
    QUIT_SIG="$HOST_OUT/couch-quit-ready.txt"
    REJOIN_SIG="$HOST_OUT/couch-rejoin-ready.txt"

    if (( PLAYER_IDX == CURRENT_HOST )); then
        rm -f "$HANDOVER_SIG" "$QUIT_SIG" "$REJOIN_SIG" "$HOST_LOG"
        printf '%s\n' "$PLAYER_IDX" > "$COUCH_STATE_DIR/host-player"
        if (( IS_HANDOVER == 1 )); then
            SAVE_FILE="$(resolve_save handover "$OLD_HOST" "$HANDOVER_SIG_MTIME")"
        else
            ACTION="${COUCH_ACTION:-continue}"
            if [[ -f "$NEXT_ACTION_FILE" ]]; then
                ACTION="$(tr -d '[:space:]' < "$NEXT_ACTION_FILE")"
                rm -f "$NEXT_ACTION_FILE"
            fi
            SAVE_FILE="$(resolve_save "$ACTION")"
        fi
        echo "[partydeck-wrapper] Player $PLAYER_IDX hosting $SAVE_FILE"
        "$FACTORIO_BIN" \
            --config "$CFG_FILE" \
            --host "$SAVE_FILE" \
            --port "$COUCH_GAME_PORT" \
            --server-settings "$SERVER_SETTINGS" \
            --enable-lua-udp "$COUCH_UDP_PORT" &
        GAME_PID=$!
    else
        wait_for_host_log "$HOST_LOG" || true
        HOST_PORT="$(host_port_from_log "$HOST_LOG")"
        echo "[partydeck-wrapper] Player $PLAYER_IDX connecting to 127.0.0.1:$HOST_PORT (host=P$CURRENT_HOST)"
        "$FACTORIO_BIN" \
            --config "$CFG_FILE" \
            --mp-connect "127.0.0.1:$HOST_PORT" &
        GAME_PID=$!
    fi

    # Supervise this Factorio process for clean Save & Quit or Host Handover signals
    HANDOVER_TRIGGERED=0
    while kill -0 "$GAME_PID" 2>/dev/null; do
        if [[ -f "$REJOIN_SIG" ]]; then
            # New controller: the world is saved; everyone closes and the launcher
            # reopens the join screen (see launcher/gaming-mode.sh).
            echo "[partydeck-wrapper] Rejoin signal seen; closing Player $PLAYER_IDX."
            touch "$COUCH_STATE_DIR/rejoin-requested"
            sleep 0.5
            kill "$GAME_PID" 2>/dev/null || true
            wait "$GAME_PID" 2>/dev/null || true
            GAME_PID=""
            if (( PLAYER_IDX == CURRENT_HOST )); then
                sync_host_saves_to_canonical "$CURRENT_HOST"
            fi
            exit 0
        fi

        if [[ -f "$QUIT_SIG" ]]; then
            echo "[partydeck-wrapper] Save & Quit signal seen; closing Player $PLAYER_IDX cleanly."
            sleep 0.5
            kill "$GAME_PID" 2>/dev/null || true
            wait "$GAME_PID" 2>/dev/null || true
            GAME_PID=""
            if (( PLAYER_IDX == CURRENT_HOST )); then
                sync_host_saves_to_canonical "$CURRENT_HOST"
            fi
            exit 0
        fi

        if [[ -f "$HANDOVER_SIG" ]]; then
            leaving_idx="$(sed -n 's/^player_index=\([0-9]*\).*/\1/p' "$HANDOVER_SIG" | head -n1)"
            leaving_idx="${leaving_idx:-$CURRENT_HOST}"

            if (( leaving_idx != CURRENT_HOST )); then
                if (( PLAYER_IDX == leaving_idx )); then
                    echo "[partydeck-wrapper] Non-host Player $PLAYER_IDX leaving cleanly."
                    rm -f "$ALIVE_FILE" "$HANDOVER_SIG"
                    kill "$GAME_PID" 2>/dev/null || true
                    wait "$GAME_PID" 2>/dev/null || true
                    GAME_PID=""
                    exit 0
                fi
                sleep 0.5
                continue
            fi

            echo "[partydeck-wrapper] Host handover signal seen by Player $PLAYER_IDX (host=P$CURRENT_HOST)."
            HANDOVER_TRIGGERED=1
            HANDOVER_SIG_MTIME="$(file_mtime "$HANDOVER_SIG")"
            # Brief pause so all sibling wrappers observe the signal before the next host clears it
            sleep 1
            kill "$GAME_PID" 2>/dev/null || true
            wait "$GAME_PID" 2>/dev/null || true
            GAME_PID=""
            if (( PLAYER_IDX == CURRENT_HOST )); then
                sync_host_saves_to_canonical "$CURRENT_HOST"
            fi
            break
        fi

        sleep 0.5
    done

    if (( HANDOVER_TRIGGERED == 1 )); then
        if (( PLAYER_IDX == CURRENT_HOST )); then
            # Departing host exits cleanly; PartyDeck KWin hooks windowRemoved (to verify on Deck)
            echo "[partydeck-wrapper] Departing host Player $PLAYER_IDX exiting after handover save."
            exit 0
        fi
        OLD_HOST="$CURRENT_HOST"
        CURRENT_HOST="$(next_host_after "$OLD_HOST")"
        IS_HANDOVER=1
        # Wait briefly for the departing host to release the game port. The new host
        # loads the departing host's own handover save (resolve_save handover), so it
        # does not depend on the copy into the shared saves folder being finished.
        sleep 1.5
        continue
    fi

    # Normal exit
    wait "$GAME_PID" 2>/dev/null || true
    GAME_PID=""
    if (( PLAYER_IDX == CURRENT_HOST )); then
        sync_host_saves_to_canonical "$CURRENT_HOST"
    fi
    break
done

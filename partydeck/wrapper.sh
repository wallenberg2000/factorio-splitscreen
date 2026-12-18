#!/usr/bin/env bash
# PartyDeck per-instance wrapper for Factorio (#3, #4).
# Invoked by PartyDeck inside gamescope + bubblewrap:
#   wrapper.sh <INSTANCENUM> <INSTANCECOUNT> <WIDTH> <HEIGHT> <PROFILE> <GAMEDIR>
#
# - Instance 0 -> Player 1 (hosts latest save or creates a new world)
# - Instance 1..2 -> Players 2..3 (wait for host, join 127.0.0.1)
# - Re-enforces seamless borderless fullscreen (inside gamescope), controller mode,
#   and resolution-aware UI scale on EVERY launch so in-game settings cannot break borders.

set -euo pipefail

INSTANCE_NUM="${1:-0}"
INSTANCE_COUNT="${2:-2}"
TILE_WIDTH="${3:-1920}"
TILE_HEIGHT="${4:-540}"
PROFILE_NAME="${5:-p1}"
GAME_DIR="${6:-}"

PLAYER_IDX=$(( INSTANCE_NUM + 1 ))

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
HOST_LOG="$COUCH_PLAYERS_DIR/p1/data/factorio-current.log"

echo "[partydeck-wrapper] player=$PLAYER_IDX/$INSTANCE_COUNT tile=${TILE_WIDTH}x${TILE_HEIGHT} profile=$PROFILE_NAME"

if (( INSTANCE_NUM == 0 )); then
    ACTION="${COUCH_ACTION:-continue}"
    SAVE_FILE="$(resolve_save "$ACTION")"
    rm -f "$HOST_LOG"
    exec "$FACTORIO_BIN" \
        --config "$CFG_FILE" \
        --host "$SAVE_FILE" \
        --server-settings "$SERVER_SETTINGS"
else
    # Wait up to 40s for Player 1's host instance to finish loading & start listening
    elapsed=0
    while (( elapsed < 80 )); do
        if [[ -f "$HOST_LOG" ]] && grep -q "Hosting game at" "$HOST_LOG" 2>/dev/null; then
            break
        fi
        sleep 0.5
        elapsed=$(( elapsed + 1 ))
    done

    exec "$FACTORIO_BIN" \
        --config "$CFG_FILE" \
        --mp-connect 127.0.0.1
fi

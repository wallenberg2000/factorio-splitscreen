#!/usr/bin/env bash
# PartyDeck per-instance wrapper for Factorio (#3, #4, #10).
# Invoked by PartyDeck inside gamescope + bubblewrap:
#   wrapper.sh <INSTANCENUM> <INSTANCECOUNT> <WIDTH> <HEIGHT> <PROFILE> <GAMEDIR>
#
# Exactly two players. The instance number is the *seat*: side of the screen and character
# (seat 1 = the user's own name, seat 2 = Player2). Who hosts is something else:
#
#   menu  Both games open on Factorio's main menu. Whoever loads or starts a world first
#         becomes the host (#28). "Load game" makes a single-player game nobody can join, so
#         that game restarts with --host and the same world.
#   host  Runs the world. Leave hands it over to the other player (#10); Save & Quit closes both.
#   join  Connects to the host. If the host goes back to the main menu, both are in "menu" again.
#
# Fullscreen, controller mode and UI scale are set again on every launch.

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

ensure_player_env "$PLAYER_IDX"

CFG_FILE="$COUCH_PLAYERS_DIR/p${PLAYER_IDX}/config.ini"
SERVER_SETTINGS="$LAUNCHER_DIR/server-settings.json"

OTHER_IDX=$(( 3 - PLAYER_IDX ))
OWN_DATA="$COUCH_PLAYERS_DIR/p${PLAYER_IDX}/data"
OWN_OUT="$OWN_DATA/script-output"
OWN_LOG="$OWN_DATA/factorio-current.log"
SOLO_SIG="$OWN_OUT/couch-solo-ready.txt"
CLAIM_DIR="$COUCH_STATE_DIR/host-claim"     # exists while somebody hosts; mkdir decides who was first
HOST_FILE="$COUCH_STATE_DIR/host-player"    # seat number of the host
PORT_FILE="$COUCH_STATE_DIR/host-port"      # port the host really opened
ALIVE_FILE="$COUCH_STATE_DIR/alive-p${PLAYER_IDX}"
POLL="${COUCH_POLL:-0.5}"

say() { echo "[partydeck-wrapper $(date +%T)] P$PLAYER_IDX: $*"; }
say "seat $PLAYER_IDX/$INSTANCE_COUNT tile=${TILE_WIDTH}x${TILE_HEIGHT} profile=$PROFILE_NAME"

# PartyDeck gives every window a random guest name on each launch. If Factorio took that
# name, the player would get a new, empty character each time, so set our fixed name.
USERNAME="$(player_username "$PLAYER_IDX")"
if [[ -n "${GseSavePath:-}" ]]; then
    export SteamUser="$USERNAME" SteamAppUser="$USERNAME"
    mkdir -p "$GseSavePath/settings"
    ini_set "$GseSavePath/settings/configs.user.ini" "user::general" "account_name" "$USERNAME"
fi

# For layout.sh (fullscreen for one player) and the sound mixer.
printf '%s %s %s\n' "${DISPLAY:-:0}" "$TILE_WIDTH" "$TILE_HEIGHT" > "$COUCH_STATE_DIR/seat-p$PLAYER_IDX"
export SDL_AUDIO_DEVICE_APP_NAME="Factorio seat $PLAYER_IDX" SDL_APP_NAME="Factorio seat $PLAYER_IDX"

touch "$ALIVE_FILE" "$COUCH_STATE_DIR/games-started"

GAME_PID=""
RELAY_PID=""
BACKDROP_PID=""
LOG_SKIP=0          # lines of our game log that belong to an earlier phase

game_alive() { [[ -n "$GAME_PID" ]] && kill -0 "$GAME_PID" 2>/dev/null; }

start_game() {
    rm -f "$OWN_LOG" "$SOLO_SIG"
    LOG_SKIP=0
    "$FACTORIO_BIN" --config "$CFG_FILE" "$@" &
    GAME_PID=$!
}

stop_game() {
    local i
    if game_alive; then
        kill "$GAME_PID" 2>/dev/null || true
        for (( i=0; i<40; i++ )); do game_alive || break; sleep 0.25; done
        game_alive && kill -9 "$GAME_PID" 2>/dev/null || true
    fi
    [[ -n "$GAME_PID" ]] && wait "$GAME_PID" 2>/dev/null || true
    GAME_PID=""
}

stop_relay() {
    [[ -n "$RELAY_PID" ]] && kill "$RELAY_PID" 2>/dev/null || true
    RELAY_PID=""
}

new_log() { tail -n "+$(( LOG_SKIP + 1 ))" "$OWN_LOG" 2>/dev/null || true; }
log_has() { new_log | grep -E "$1" >/dev/null 2>&1; }
skip_log() { LOG_SKIP="$(wc -l < "$OWN_LOG" 2>/dev/null | tr -d ' ' || true)"; LOG_SKIP="${LOG_SKIP:-0}"; }

current_host() { [[ -d "$CLAIM_DIR" ]] && cat "$HOST_FILE" 2>/dev/null || true; }

clear_own_signals() {
    rm -f "$OWN_OUT/couch-handover-ready.txt" "$OWN_OUT/couch-quit-ready.txt" "$OWN_OUT/couch-rejoin-ready.txt"
}

# Become the host, unless the other player was first.
claim_host() {
    [[ "$(current_host)" == "$PLAYER_IDX" ]] && return 0
    [[ -d "$CLAIM_DIR" ]] && return 1
    clear_own_signals      # before the claim: the other player starts watching these files
    mkdir "$CLAIM_DIR" 2>/dev/null || return 1
    rm -f "$PORT_FILE"
    printf '%s\n' "$PLAYER_IDX" > "$HOST_FILE"
}

release_host() {
    [[ "$(current_host)" == "$PLAYER_IDX" ]] || return 0
    rm -f "$HOST_FILE" "$PORT_FILE"
    rmdir "$CLAIM_DIR" 2>/dev/null || true
}

cleanup() {
    trap - EXIT INT TERM
    rm -f "$ALIVE_FILE"
    stop_relay
    stop_game
    [[ -n "$BACKDROP_PID" ]] && kill "$BACKDROP_PID" 2>/dev/null || true
    release_host
}
trap cleanup EXIT
trap 'exit 143' INT TERM

# The world the player picked in the menu: the file named in our log, or for a new game the
# save the mod just made, which gets a name of its own.
picked_save() {
    local f new start="$OWN_DATA/saves/_autosave-couch-start.zip"
    f="$(new_log | sed -n 's/.*Loading map \(.*\.zip\): [0-9]* bytes.*/\1/p' | tail -n 1)"
    if [[ -n "$f" && -f "$f" ]]; then
        # The start save is only needed for new games (unless it is the one that was picked).
        [[ "$f" -ef "$start" ]] || rm -f "$start"
        printf "%s\n" "$f"; return 0
    fi
    [[ -f "$start" ]] || return 1
    new="$OWN_DATA/saves/$(new_world_name).zip"
    mv -f "$start" "$new"
    printf '%s\n' "$new"
}

# While seats.py runs, Leave only hides a game, and seats.py handles the mod's leave signal.
# Without it (no virtual controllers possible) the leaving game is closed, as below.
seats_active() { [[ -f "$COUCH_STATE_DIR/seats-active" ]]; }

PHASE="menu"
SAVE_FILE=""

phase_menu() {
    local host
    if ! game_alive; then
        say "Opening the main menu."
        start_game --enable-lua-udp "$(( COUCH_UDP_PORT + PLAYER_IDX ))"
    fi
    while game_alive; do
        host="$(current_host)"
        if [[ -n "$host" && "$host" != "$PLAYER_IDX" ]]; then
            say "Player $host picked a world; joining it."
            stop_game
            PHASE="join"; return 0
        fi
        if log_has "Hosting game at"; then
            # Multiplayer > Host from the menu: already open to others, no restart needed.
            if claim_host; then
                SAVE_FILE="$(picked_save || true)"
                say "Hosting from the menu: ${SAVE_FILE:-new game}"
                PHASE="host"; return 0
            fi
        elif [[ -f "$SOLO_SIG" ]]; then
            if claim_host; then
                if SAVE_FILE="$(picked_save)"; then
                    say "Picked $SAVE_FILE; opening it for both players."
                    stop_game
                    PHASE="host"; return 0
                fi
                say "Could not find the picked world; staying in single player."
                rm -f "$SOLO_SIG"
                release_host
            fi
        fi
        sleep "$POLL"
    done
    say "Closed from the menu."
    PHASE="exit"
}

phase_host() {
    local leaving sig
    if ! game_alive; then
        clear_own_signals
        rm -f "$PORT_FILE"
        say "Hosting $SAVE_FILE"
        start_game --host "$SAVE_FILE" --server-settings "$SERVER_SETTINGS" \
            --enable-lua-udp "$(( COUCH_UDP_PORT + PLAYER_IDX ))"
    fi
    remember_world "${SAVE_FILE:-}"
    while game_alive; do
        if [[ ! -s "$PORT_FILE" ]] && log_has "Hosting game at"; then
            host_port_from_log "$OWN_LOG" > "$PORT_FILE.tmp" && mv -f "$PORT_FILE.tmp" "$PORT_FILE"
            say "World is open on port $(cat "$PORT_FILE")."
        fi
        if [[ -f "$OWN_OUT/couch-rejoin-ready.txt" ]]; then
            say "World saved for a returning controller; closing."
            # gaming-mode.sh reopens this same world, with the same host.
            printf '%s %s\n' "$PLAYER_IDX" "$(file_mtime "$OWN_OUT/couch-rejoin-ready.txt")" > "$COUCH_STATE_DIR/rejoin-requested"
            sleep 1; stop_game; sync_host_saves_to_canonical "$PLAYER_IDX"
            PHASE="exit"; return 0
        fi
        if [[ -f "$OWN_OUT/couch-quit-ready.txt" ]]; then
            say "Save & Quit."
            sleep 1; stop_game; sync_host_saves_to_canonical "$PLAYER_IDX"
            PHASE="exit"; return 0
        fi
        sig="$OWN_OUT/couch-handover-ready.txt"
        if [[ -f "$sig" ]] && ! seats_active; then
            leaving="$(sed -n 's/^player_index=\([0-9]*\).*/\1/p' "$sig" | head -n 1)"
            if [[ "${leaving:-$PLAYER_IDX}" == "$PLAYER_IDX" ]]; then
                say "Leaving; the other player takes over."
                rm -f "$ALIVE_FILE"
                sleep 1; stop_game; sync_host_saves_to_canonical "$PLAYER_IDX"
                PHASE="exit"; return 0
            fi
            # The other player leaves: their own wrapper closes their game and removes the file.
        fi
        if log_has "ServerMultiplayerManager.*to\((DisconnectingScheduled|Disconnecting|Disconnected|Closed)\)"; then
            say "Back on the main menu."
            sync_host_saves_to_canonical "$PLAYER_IDX"
            skip_log; rm -f "$SOLO_SIG"
            release_host
            PHASE="menu"; return 0
        fi
        sleep "$POLL"
    done
    say "Game closed."
    sync_host_saves_to_canonical "$PLAYER_IDX"
    PHASE="exit"
}

connect_to_host() {
    local i
    stop_relay
    if command -v python3 >/dev/null 2>&1; then
        python3 "$LAUNCHER_DIR/port-relay.py" "$COUCH_RELAY_PORT" "$PORT_FILE" &
        RELAY_PID=$!
        sleep 0.3
        if kill -0 "$RELAY_PID" 2>/dev/null; then
            start_game --mp-connect "127.0.0.1:$COUCH_RELAY_PORT"
            return 0
        fi
        RELAY_PID=""
    fi
    # Without the relay: wait until the host is ready, then start.
    for (( i=0; i<240; i++ )); do
        [[ -s "$PORT_FILE" ]] && break
        [[ "$(current_host)" == "$OTHER_IDX" ]] || return 0
        sleep 0.5
    done
    start_game --mp-connect "127.0.0.1:$(cat "$PORT_FILE" 2>/dev/null || echo "$COUCH_GAME_PORT")"
}

phase_join() {
    local out="$COUCH_PLAYERS_DIR/p${OTHER_IDX}/data/script-output"
    local sig="$out/couch-handover-ready.txt" leaving mtime tries=0
    say "Connecting to player $OTHER_IDX."
    connect_to_host
    while true; do
        if [[ -f "$out/couch-rejoin-ready.txt" || -f "$out/couch-quit-ready.txt" ]]; then
            say "The world is saved; closing."
            [[ -f "$out/couch-rejoin-ready.txt" ]] && touch "$COUCH_STATE_DIR/rejoin-requested"
            PHASE="exit"; return 0
        fi
        if [[ -f "$sig" ]] && ! seats_active; then
            leaving="$(sed -n 's/^player_index=\([0-9]*\).*/\1/p' "$sig" | head -n 1)"
            if [[ "$leaving" == "$PLAYER_IDX" ]]; then
                say "Leaving; player $OTHER_IDX plays on."
                rm -f "$ALIVE_FILE" "$sig"
                PHASE="exit"; return 0
            fi
            mtime="$(file_mtime "$sig")"
            say "Player $OTHER_IDX left; taking over the world."
            # Take the claim before closing our game, or the leaving host would release it.
            clear_own_signals
            rm -f "$PORT_FILE"
            mkdir -p "$CLAIM_DIR"
            printf '%s\n' "$PLAYER_IDX" > "$HOST_FILE"
            stop_relay; stop_game
            # Read the departing host's own save, so we don't wait for the copy to the shared folder.
            SAVE_FILE="$(resolve_save handover "$OTHER_IDX" "$mtime")"
            PHASE="host"; return 0
        fi
        if [[ "$(current_host)" != "$OTHER_IDX" ]]; then
            say "Player $OTHER_IDX closed the world; back to the main menu."
            stop_relay
            # A game that was still loading would end on an error; one that was playing is
            # already on its way to the menu.
            log_has "ClientMultiplayerManager.*to\(InGame\)" || stop_game
            skip_log; rm -f "$SOLO_SIG"
            PHASE="menu"; return 0
        fi
        if ! game_alive; then
            say "Game closed."
            PHASE="exit"; return 0
        fi
        if [[ -f "$SOLO_SIG" ]] || log_has "to\(InitializationFailed\)|from\(Connecting\) to\(Disconnected\)"; then
            tries=$(( tries + 1 ))
            if (( tries > 5 )); then
                say "Could not connect to player $OTHER_IDX after 5 tries."
                PHASE="exit"; return 0
            fi
            say "Not connected; trying again ($tries)."
            stop_game
            connect_to_host
        fi
        sleep "$POLL"
    done
}

# How gaming-mode.sh wants this session to start: "menu", "new" (fresh world on the left) or
# "rejoin <host seat> <time>" (a controller came back: straight into the running world).
read -r START_MODE START_HOST START_TIME < "$COUCH_STATE_DIR/start-mode" 2>/dev/null || true
START_HOST="${START_HOST:-1}"
if [[ "${START_MODE:-menu}" == "new" || "${START_MODE:-menu}" == "rejoin" ]] && (( INSTANCE_COUNT >= 2 || PLAYER_IDX == START_HOST )); then
    if (( PLAYER_IDX == START_HOST )); then
        claim_host || true
        SAVE_FILE="$(resolve_save "$START_MODE" "$START_HOST" "${START_TIME:-0}")"
        PHASE="host"
    else
        for (( i=0; i<60; i++ )); do [[ -n "$(current_host)" ]] && break; sleep 0.5; done
        PHASE="join"
        [[ -n "$(current_host)" ]] || PHASE="menu"
    fi
fi

# Must be there before the first game window: see backdrop.py.
if command -v python3 >/dev/null 2>&1 && [[ -n "${DISPLAY:-}" ]]; then
    python3 "$LAUNCHER_DIR/backdrop.py" "$TILE_WIDTH" "$TILE_HEIGHT" &
    BACKDROP_PID=$!
fi

while [[ "$PHASE" != "exit" ]]; do
    "phase_$PHASE"
    if [[ "$PHASE" == "host" ]] && [[ -n "$RELAY_PID" ]]; then stop_relay; fi
done

# Let the other player see our last signal before the claim goes away.
if [[ "$(current_host)" == "$PLAYER_IDX" ]]; then sleep 1; fi

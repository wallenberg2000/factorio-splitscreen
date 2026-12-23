#!/usr/bin/env bash
# Single Gaming Mode shortcut entrypoint (#4).
# Added as a non-Steam game in Steam (with Steam Input DISABLED).
#
# Flow:
#   1. Pull latest release if online (3s timeout, silent offline fallback via update.sh).
#   2. Sync bundled couch-coop mod and PartyDeck Factorio handler.
#   3. Start PartyDeck in Gaming Mode (seamless borderless gamescope + KWin tiling);
#      reopen the running world when a controller comes back mid-game.

set -euo pipefail

export COUCH_HOME="${COUCH_HOME:-$HOME/factorio-splitscreen}"
CURRENT_DIR="$COUCH_HOME/current"

# Both games open on the main menu (#28). --new: straight into a fresh world instead.
mkdir -p "$COUCH_HOME/state"
START_MODE="menu"
[[ "${1:-}" == "--new" ]] && START_MODE="new"

# 1. Auto-update (never blocks launch if offline or if GitHub fails)
version_before="$(readlink -f "$CURRENT_DIR" || true)"
if [[ -x "$CURRENT_DIR/launcher/update.sh" ]]; then
    "$CURRENT_DIR/launcher/update.sh" || true
elif [[ -x "$COUCH_HOME/launcher/update.sh" ]]; then
    "$COUCH_HOME/launcher/update.sh" || true
fi

# Updated: go on with the new version's own start script, not with this old one. Only once,
# so it can never keep restarting itself.
if [[ -z "${COUCH_RESTARTED:-}" && -x "$CURRENT_DIR/launcher/gaming-mode.sh" &&
      "$(readlink -f "$CURRENT_DIR" || true)" != "$version_before" ]]; then
    export COUCH_RESTARTED=1
    exec "$CURRENT_DIR/launcher/gaming-mode.sh" "$@"
fi

# Re-resolve current directory after potential update
if [[ -d "$CURRENT_DIR/launcher" ]]; then
    ROOT_DIR="$CURRENT_DIR"
else
    ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fi

# shellcheck disable=SC1091
source "$ROOT_DIR/launcher/common.sh"
# shellcheck disable=SC1091
source "$ROOT_DIR/launcher/saves.sh"

mkdir -p "$COUCH_MODS_DIR" "$COUCH_SAVES_DIR" "$COUCH_STATE_DIR"

# 1b. Merge regular Factorio saves and split-screen saves (newer-wins, non-destructive)
#     and mirror into each player's isolated saves/ folder before any client starts.
sync_saves_before_launch

# 2. Sync companion mod so all players have the latest couch-coop
if [[ -d "$ROOT_DIR/mod/couch-coop" ]]; then
    rm -rf "$COUCH_MODS_DIR/couch-coop"
    cp -r "$ROOT_DIR/mod/couch-coop" "$COUCH_MODS_DIR/couch-coop"
fi

# 3. Sync PartyDeck Factorio handler into PartyDeck's handlers folder
PARTYDECK_HANDLERS_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/partydeck/handlers/factorio-splitscreen"
mkdir -p "$PARTYDECK_HANDLERS_DIR"
cp "$ROOT_DIR/partydeck/handler.json" "$PARTYDECK_HANDLERS_DIR/handler.json"
cp "$ROOT_DIR/partydeck/wrapper.sh" "$PARTYDECK_HANDLERS_DIR/wrapper.sh"
chmod +x "$PARTYDECK_HANDLERS_DIR/wrapper.sh"
# PartyDeck runs each player from tmp/game-N: the Steam game folder with the handler's
# overlay/ folder layered on top. exec is looked up there, so the wrapper must be in overlay/.
mkdir -p "$PARTYDECK_HANDLERS_DIR/overlay"
cp "$ROOT_DIR/partydeck/wrapper.sh" "$PARTYDECK_HANDLERS_DIR/overlay/wrapper.sh"
chmod +x "$PARTYDECK_HANDLERS_DIR/overlay/wrapper.sh"

# Point handler's path_gameroot to $PARTYDECK_HANDLERS_DIR (which contains wrapper.sh),
# because PartyDeck resolves exec as gamedir.join(exec). wrapper.sh discovers Factorio
# itself via find_factorio_bin; Goldberg (use_goldberg=true) binds sdk32/sdk64 via
# PATH_STEAM and does not depend on path_gameroot.
if command -v python3 >/dev/null 2>&1; then
    python3 - "$PARTYDECK_HANDLERS_DIR/handler.json" "$PARTYDECK_HANDLERS_DIR" <<'PY'
import json, sys
p, root = sys.argv[1], sys.argv[2]
with open(p, "r", encoding="utf-8") as f:
    data = json.load(f)
data["path_gameroot"] = root
with open(p, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
PY
fi

# 4. Launch PartyDeck at the join screen for our handler; auto_join presses the buttons
#    there, so nobody has to. partydeck --kwin starts a KWin session and returns at once, so we find
#    that session and wait for it. session-watch.sh closes it when everyone has quit, or
#    when a controller was added mid-game (then we open the join screen again).
PARTYDECK_DIR="$COUCH_HOME/partydeck"
LOG="$COUCH_STATE_DIR/launch.log"
if [[ ! -x "$PARTYDECK_DIR/partydeck" ]]; then
    echo "ERROR: PartyDeck not found in $PARTYDECK_DIR/." >&2
    echo "Start the shortcut once while online, or run install.sh again." >&2
    exit 1
fi
# Gaming Mode's gamescope only shows a window tagged with the running game's Steam app id
# (STEAM_GAME). Steam's overlay library normally tags game windows, but kwin_wayland has
# file capabilities, so that library can't load into it, and the screen would stay on
# Steam's loading spinner. Tag KWin's window ourselves once it appears.
tag_kwin_window() {
    [[ -n "${GAMESCOPE_WAYLAND_DISPLAY:-}" ]] || return 0
    command -v xprop >/dev/null && command -v xwininfo >/dev/null || return 0
    local appid d win _
    # Steam passes the app id it started. For a non-Steam shortcut SteamAppId is 0 and
    # the id sits in the top 32 bits of SteamGameId.
    appid="${SteamAppId:-0}"
    if [[ ! "$appid" =~ ^[1-9][0-9]*$ ]]; then
        if [[ "${SteamGameId:-}" =~ ^[0-9]{11,}$ ]]; then
            # Too big for bash arithmetic (unsigned 64-bit), so let Python shift it.
            appid="$(python3 -c 'import sys; print(int(sys.argv[1]) >> 32)' "$SteamGameId" || true)"
        else
            appid="${SteamGameId:-427520}"
        fi
    fi
    [[ "$appid" =~ ^[1-9][0-9]*$ ]] || appid=427520
    for _ in $(seq 1 60); do
        for d in :0 :1; do
            win="$(DISPLAY=$d xwininfo -root -children 2>/dev/null \
                | awk '/"KDE Wayland Compositor/ {print $1; exit}' || true)"
            if [[ -n "$win" ]]; then
                DISPLAY=$d xprop -id "$win" -f STEAM_GAME 32c -set STEAM_GAME "$appid" \
                    && echo "[gaming-mode $(date +%T)] Showing PartyDeck (window $win on $d, app $appid)."
                return 0
            fi
        done
        sleep 0.5
    done
    echo "[gaming-mode $(date +%T)] KWin window not found; the screen may stay on loading."
}

# PartyDeck checks GitHub for its own updates on every start and ignores every controller
# until that finishes; on slow Wi-Fi the join screen then looks frozen. We update PartyDeck
# ourselves (update.sh), so turn its check off. Also split two players side by side.
# Other settings in the file are kept.
PD_SETTINGS="${PARTYDECK_DATA_DIR:-$HOME/.local/share/partydeck}/settings.json"
mkdir -p "$(dirname "$PD_SETTINGS")"
apply_pd_settings() {
python3 - "$PD_SETTINGS" <<'EOF' || echo "[gaming-mode $(date +%T)] Could not write PartyDeck's settings." >> "$LOG"
import json, os, sys
p = sys.argv[1]
d = {}
if os.path.exists(p):
    try:
        d = json.load(open(p))
    except Exception:
        d = {}
want = {
    "check_for_updates": False,
    # Two players side by side (left/right) instead of top/bottom.
    "vertical_two_player": True,
}
if any(d.get(k) != v for k, v in want.items()):
    d.update(want)
    json.dump(d, open(p, "w"), indent=2)
EOF
}

# Gaming Mode sets SDL_ENABLE_STEAM_SCREEN_KEYBOARD, so SDL (in gamescope and Factorio)
# runs `steam steam://open/keyboard` whenever text input starts. Inside PartyDeck each
# player has their own home folder, so that starts a fresh Steam install ("Checking for
# available updates" over the game). Turn it off for the split-screen session.
unset SDL_ENABLE_STEAM_SCREEN_KEYBOARD
# Gaming Mode also tells SDL to ignore every real controller (Xbox, DualSense, 8BitDo...),
# so games only see Steam's virtual pads. PartyDeck hands each player their real
# controller instead, so that list would leave Factorio with no controller at all.
unset SDL_GAMECONTROLLER_IGNORE_DEVICES
# SDL also opens Steam's keyboard whenever SteamDeck=1 is set. Each such Steam downloads a
# full Steam client (about 5 GB) into the player's home folder, which filled the Deck.
unset SteamDeck
# And in case anything else still tries: a stand-in xdg-open that drops steam:// links
# (the real Steam keeps running and still handles its own overlay and keyboard).
SHIM_DIR="$COUCH_STATE_DIR/shims"
mkdir -p "$SHIM_DIR"
cat > "$SHIM_DIR/xdg-open" <<'SHIM'
#!/usr/bin/env bash
case "${1:-}" in steam://*) exit 0 ;; esac
exec /usr/bin/xdg-open "$@"
SHIM
chmod +x "$SHIM_DIR/xdg-open"
export PATH="$SHIM_DIR:$PATH"

games_started() { pgrep -f "factorio-splitscreen/players/p[0-9]/config.ini" >/dev/null 2>&1; }

# Get past PartyDeck's join screen without the players doing anything (#24): the first two
# controllers in seat order (see COUCH_SEAT_ORDER in common.sh) are added for them. Steam's
# loading screen stays in front until the games are there. If this doesn't work, the join
# screen is shown and works as before: everyone presses A, then Start.
auto_join() {
    local kwin_pid="$1" pads=() round i
    if [[ -f "$COUCH_STATE_DIR/virtual-pads" ]]; then
        read -ra pads < "$COUCH_STATE_DIR/virtual-pads" || true
    else
        mapfile -t pads < <(list_pads | head -n 2 | cut -d ' ' -f 1)
    fi
    if (( ${#pads[@]} == 2 )); then
        sleep 3
        for round in 1 2 3; do
            env -u LD_PRELOAD -u LD_LIBRARY_PATH python3 "$ROOT_DIR/launcher/autojoin.py" "${pads[0]}" "${pads[1]}" || break
            for (( i=0; i<12; i++ )); do
                kill -0 "$kwin_pid" 2>/dev/null || return 0
                if games_started; then
                    echo "[gaming-mode $(date +%T)] Both players joined by themselves (try $round)."
                    tag_kwin_window
                    return 0
                fi
                sleep 0.5
            done
        done
        echo "[gaming-mode $(date +%T)] Could not join by itself; showing the join screen."
    fi
    touch "$COUCH_STATE_DIR/seats-manual"
    tag_kwin_window
}

# A session that did not end by itself leaves tmp/game-N mounted with old contents. Each
# mount is also a running program, so Steam would think Factorio is still open and refuse to
# start it ("Game already running").
unmount_games() {
    local m
    for m in "${PD_SETTINGS%/*}"/tmp/game-*; do
        if [[ -d "$m" ]] && grep -qF " $m " /proc/mounts; then
            fusermount -u "$m" 2>/dev/null || fusermount -uz "$m" 2>/dev/null || true
        fi
    done
}
# One virtual controller per player that stays for the whole session (seats.py).
SEATS_PID=""
start_seats() {
    local pads=() i
    stop_seats
    mapfile -t pads < <(list_pads | head -n 2)
    (( ${#pads[@]} == 2 )) || return 0
    echo "[gaming-mode $(date +%T)] Left: ${pads[0]}. Right: ${pads[1]}."
    [[ -w /dev/uinput ]] || return 0
    env -u LD_PRELOAD -u LD_LIBRARY_PATH python3 "$ROOT_DIR/launcher/seats.py" "$COUCH_HOME" "${pads[0]%% *}" "${pads[1]%% *}" &
    SEATS_PID=$!
    for (( i=0; i<120; i++ )); do
        [[ -f "$COUCH_STATE_DIR/seats-active" ]] && return 0
        kill -0 "$SEATS_PID" 2>/dev/null || break
        sleep 0.1
    done
    echo "[gaming-mode $(date +%T)] No virtual controllers; players use their own directly."
}
stop_seats() {
    [[ -n "$SEATS_PID" ]] && { kill "$SEATS_PID"; wait "$SEATS_PID"; } 2>/dev/null || true
    SEATS_PID=""
    rm -f "$COUCH_STATE_DIR"/{seats-active,virtual-pads,seats-manual}
}

trap 'stop_seats; unmount_games' EXIT
trap 'exit 143' INT TERM

cd "$PARTYDECK_DIR"
crashes=0
while true; do
    # Leftovers of an earlier session. Done here and not by a player's wrapper: both start
    # at the same time, so neither may clean up after the other has begun.
    rm -rf "$COUCH_STATE_DIR/host-claim"
    rm -f "$COUCH_STATE_DIR"/{rejoin-requested,games-started,host-player,host-port,alive-p*,seat-p*} \
        "$COUCH_PLAYERS_DIR"/p*/data/script-output/couch-{handover,quit,rejoin,solo}-ready.txt
    printf '%s\n' "$START_MODE" > "$COUCH_STATE_DIR/start-mode"
    apply_pd_settings
    start_seats >> "$LOG" 2>&1
    unmount_games
    # Remove any Steam client a player window downloaded into its own home folder
    # (several GB each); the real Steam lives in ~/.local/share/Steam and is not touched.
    for s in "${PD_SETTINGS%/*}"/profiles/*/home/.local/share/Steam \
             "${PD_SETTINGS%/*}"/profiles/.*/home/.local/share/Steam; do
        case "$s" in */profiles/./*|*/profiles/../*) continue ;; esac
        if [[ -d "$s" && ! -L "$s" ]]; then
            rm -rf -- "$s"
            echo "[gaming-mode $(date +%T)] Removed a stray Steam copy: $s" >> "$LOG"
        fi
    done
    ./partydeck --kwin --fullscreen --handler factorio-splitscreen >> log.txt 2>&1 || true
    KWIN_PID=""
    for _ in $(seq 1 20); do
        KWIN_PID="$(pgrep -n -f -- "kwin_wayland --xwayland .*--exit-with-session" || true)"
        [[ -n "$KWIN_PID" ]] && break
        sleep 0.5
    done
    if [[ -z "$KWIN_PID" ]]; then
        echo "[gaming-mode $(date +%T)] PartyDeck session not found; see $PARTYDECK_DIR/log.txt" >> "$LOG"
        exit 1
    fi
    auto_join "$KWIN_PID" >> "$LOG" 2>&1 &
    AUTO_JOIN_PID=$!
    "$ROOT_DIR/launcher/session-watch.sh" "$KWIN_PID" || true
    while kill -0 "$KWIN_PID" 2>/dev/null; do sleep 0.3; done
    kill "$AUTO_JOIN_PID" 2>/dev/null || true
    if [[ -f "$COUCH_STATE_DIR/rejoin-requested" ]]; then
        # "<host seat> <time of the save>"; empty when nobody had opened a world yet.
        read -r REJOIN_HOST REJOIN_TIME < "$COUCH_STATE_DIR/rejoin-requested" || true
        if [[ -n "${REJOIN_HOST:-}" ]]; then
            START_MODE="rejoin $REJOIN_HOST ${REJOIN_TIME:-0}"
        else
            START_MODE="menu"
        fi
        echo "[gaming-mode $(date +%T)] A controller came back; opening split screen again ($START_MODE)." >> "$LOG"
        sleep 1
        continue
    fi
    # B (circle) on PartyDeck's still empty join screen crashes PartyDeck, and that is just
    # what Steam's loading screen offers as "Abort game". No game was started, so try again.
    if [[ ! -f "$COUCH_STATE_DIR/games-started" ]] && (( crashes < 2 )) \
        && tail -n 5 log.txt 2>/dev/null | grep -q "panicked at"; then
        crashes=$(( crashes + 1 ))
        echo "[gaming-mode $(date +%T)] PartyDeck crashed before the games started; trying again ($crashes)." >> "$LOG"
        sleep 1
        continue
    fi
    break
done

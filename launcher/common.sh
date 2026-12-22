#!/usr/bin/env bash
# Common paths, Factorio binary discovery, and per-player config enforcement.
# Runs on SteamOS (bash + standard coreutils, no extra packages).

set -euo pipefail

REAL_USER="${USER:-$(id -un 2>/dev/null || echo "")}"
if [[ -n "$REAL_USER" ]] && command -v getent >/dev/null 2>&1; then
    COUCH_REAL_HOME="${COUCH_REAL_HOME:-$(getent passwd "$REAL_USER" 2>/dev/null | cut -d: -f6 || echo "$HOME")}"
else
    COUCH_REAL_HOME="${COUCH_REAL_HOME:-$HOME}"
fi

COUCH_HOME="${COUCH_HOME:-$COUCH_REAL_HOME/factorio-splitscreen}"
COUCH_SAVES_DIR="$COUCH_HOME/saves"
COUCH_MODS_DIR="$COUCH_HOME/mods"
COUCH_PLAYERS_DIR="$COUCH_HOME/players"
COUCH_STATE_DIR="$COUCH_HOME/state"

# Normal single-player Factorio folder (used to share saves & Player 1's username).
# Set COUCH_SYNC_VANILLA_SAVES=0 in settings.env or tests to keep split-screen saves isolated.
COUCH_VANILLA_DIR="${COUCH_VANILLA_DIR:-$COUCH_REAL_HOME/.factorio}"
COUCH_VANILLA_SAVES_DIR="${COUCH_VANILLA_SAVES_DIR:-$COUCH_VANILLA_DIR/saves}"
COUCH_VANILLA_PLAYER_DATA="${COUCH_VANILLA_PLAYER_DATA:-$COUCH_VANILLA_DIR/player-data.json}"
COUCH_SYNC_VANILLA_SAVES="${COUCH_SYNC_VANILLA_SAVES:-1}"

# Optional user overrides (e.g. COUCH_RESOLUTION=4k, COUCH_GRAPHICS_QUALITY=normal)
if [[ -f "$COUCH_HOME/settings.env" ]]; then
    # shellcheck disable=SC1091
    source "$COUCH_HOME/settings.env"
fi

COUCH_RESOLUTION="${COUCH_RESOLUTION:-1080p}"
COUCH_GRAPHICS_QUALITY="${COUCH_GRAPHICS_QUALITY:-normal}"
COUCH_VRAM_USAGE="${COUCH_VRAM_USAGE:-low}"
COUCH_AUTOSAVE_INTERVAL="${COUCH_AUTOSAVE_INTERVAL:-5}"
COUCH_AUTOSAVE_SLOTS="${COUCH_AUTOSAVE_SLOTS:-5}"

find_factorio_bin() {
    if [[ -n "${FACTORIO_BIN:-}" && -x "$FACTORIO_BIN" ]]; then
        printf '%s\n' "$FACTORIO_BIN"
        return 0
    fi

    # Prefer standalone DRM-free build (no Steam API / no Steam Cloud username collision).
    local candidates=(
        "$COUCH_HOME/factorio/bin/x64/factorio"
        "$HOME/.local/share/Steam/steamapps/common/Factorio/bin/x64/factorio"
        "$HOME/.steam/steam/steamapps/common/Factorio/bin/x64/factorio"
    )
    local c
    for c in "${candidates[@]}"; do
        if [[ -x "$c" ]]; then
            printf '%s\n' "$c"
            return 0
        fi
    done

    echo "ERROR: Factorio binary not found. Checked:" >&2
    printf '  - %s\n' "${candidates[@]}" >&2
    return 1
}

# UI scale for a player. The PartyDeck wrapper sets COUCH_UI_SCALE from the real tile width.
ui_scale_for_player() {
    printf '%s\n' "${COUCH_UI_SCALE:-1.0}"
}

# Set or append a key=value under a specific [section] in an INI file.
ini_set() {
    local file="$1"
    local section="$2"
    local key="$3"
    local value="$4"

    if [[ ! -f "$file" ]]; then
        printf '[%s]\n%s=%s\n' "$section" "$key" "$value" > "$file"
        return 0
    fi

    local tmp
    tmp="$(mktemp)"
    awk -v sec="$section" -v k="$key" -v v="$value" '
        BEGIN { in_sec = 0; found_sec = 0; written = 0 }
        /^\[.*\]$/ {
            if (in_sec && !written) {
                print k "=" v
                written = 1
            }
            in_sec = ($0 == "[" sec "]")
            if (in_sec) found_sec = 1
            print
            next
        }
        in_sec && $0 ~ "^;?[[:space:]]*" k "[[:space:]]*=" {
            if (!written) {
                print k "=" v
                written = 1
            }
            next
        }
        { print }
        END {
            if (in_sec && !written) {
                print k "=" v
                written = 1
            } else if (!found_sec) {
                print ""
                print "[" sec "]"
                print k "=" v
            }
        }
    ' "$file" > "$tmp"
    mv "$tmp" "$file"
}

# Read the user's real Factorio username from ~/.factorio/player-data.json if present,
# so Player 1 keeps the same character and inventory when opening co-op saves in normal
# single-player Factorio. Falls back to "Player1".
player_username() {
    local player_idx="$1"
    if (( player_idx == 1 )) && [[ "$COUCH_SYNC_VANILLA_SAVES" == "1" && -f "$COUCH_VANILLA_PLAYER_DATA" ]]; then
        local real_name
        real_name="$(sed -n 's/.*"service-username"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$COUCH_VANILLA_PLAYER_DATA" | head -n1)"
        if [[ -n "$real_name" && "$real_name" != "Player2" && "$real_name" != "Player3" ]]; then
            printf '%s\n' "$real_name"
            return 0
        fi
    fi
    printf 'Player%s\n' "$player_idx"
}

# Prepare a player's isolated folder and re-enforce seamless borderless + controller settings
# on EVERY launch so in-game settings changes cannot break borders or layout.
ensure_player_env() {
    local player_idx="$1"
    local pdir="$COUCH_PLAYERS_DIR/p$player_idx"
    local pdata="$pdir/data"
    local cfg="$pdir/config.ini"
    local pjson="$pdata/player-data.json"
    local scale
    scale="$(ui_scale_for_player)"

    mkdir -p "$COUCH_SAVES_DIR" "$COUCH_MODS_DIR" "$COUCH_STATE_DIR" "$pdata/saves"

    # Keep each player's saves/ folder isolated so multiple clients can never write
    # _autosave*.zip to the same file simultaneously. The launcher syncs only the
    # host's saves into $COUCH_SAVES_DIR on handover/quit.
    # Share mods/ by symlink (moving any pre-existing files first instead of deleting).
    if [[ ! -L "$pdata/mods" ]]; then
        if [[ -d "$pdata/mods" ]]; then
            cp -rn "$pdata/mods/." "$COUCH_MODS_DIR/" 2>/dev/null || true
            rm -rf "$pdata/mods"
        fi
        ln -s "$COUCH_MODS_DIR" "$pdata/mods"
    fi

    # Without this first line Factorio calls the file invalid and asks on the main menu
    # whether to reset it.
    if ! head -n 1 "$cfg" 2>/dev/null | grep -q "^; version="; then
        { echo "; version=13"; cat "$cfg" 2>/dev/null || true; } > "$cfg.tmp"
        mv -f "$cfg.tmp" "$cfg"
    fi

    # Enforce paths, controller mode, seamless borderless fullscreen inside gamescope,
    # per-player UI scale, Deck graphics preset, and frequent autosaves.
    ini_set "$cfg" "path" "read-data" "__PATH__executable__/../../data"
    ini_set "$cfg" "path" "write-data" "$pdata"
    ini_set "$cfg" "general" "locale" "en"

    # Seamless borderless lock: Factorio runs fullscreen inside its gamescope tile
    # (which KWin tiles with noBorder=true). Re-enforced on every start so in-game
    # settings toggles cannot leave borders or break tiling.
    ini_set "$cfg" "graphics" "full-screen" "${COUCH_FULLSCREEN:-true}"
    ini_set "$cfg" "graphics" "graphics-quality" "$COUCH_GRAPHICS_QUALITY"
    ini_set "$cfg" "graphics" "video-memory-usage" "$COUCH_VRAM_USAGE"

    ini_set "$cfg" "interface" "automatic-ui-scale" "false"
    ini_set "$cfg" "interface" "custom-ui-scale" "$scale"
    ini_set "$cfg" "interface" "show-tips-and-tricks-notifications" "false"

    ini_set "$cfg" "input" "input-method" "game-controller"

    ini_set "$cfg" "other" "autosave-interval" "$COUCH_AUTOSAVE_INTERVAL"
    ini_set "$cfg" "other" "autosave-slots" "$COUCH_AUTOSAVE_SLOTS"

    # Fixed per-player username (preserves character & inventory across host handovers;
    # Player 1 aligns with ~/.factorio/player-data.json so single-player and co-op share
    # the same character) plus LAN-only host settings with no password or online verification.
    local username
    username="$(player_username "$player_idx")"
    if [[ ! -f "$pjson" ]]; then
        cat > "$pjson" <<EOF
{
  "service-username": "${username}",
  "last-multiplayer-host-settings": {
    "name": "Factorio Couch Co-op",
    "description": "Local split-screen session",
    "max_players": 4,
    "visibility": {
      "public": false,
      "lan": true
    },
    "game_password": "",
    "require_user_verification": false,
    "autosave_interval": ${COUCH_AUTOSAVE_INTERVAL},
    "autosave_slots": ${COUCH_AUTOSAVE_SLOTS},
    "afk_autokick_interval": 0,
    "auto_pause": false,
    "only_admins_can_pause_the_game": false
  }
}
EOF
    elif (( player_idx == 1 )) && [[ "$username" != "Player1" ]]; then
        # Upgrade an earlier default "Player1" to the user's real Factorio username.
        if grep -q '"service-username"[[:space:]]*:[[:space:]]*"Player1"' "$pjson" 2>/dev/null; then
            local tmp_pjson
            tmp_pjson="$(mktemp)"
            sed "s/\"service-username\"[[:space:]]*:[[:space:]]*\"Player1\"/\"service-username\": \"${username}\"/" "$pjson" > "$tmp_pjson"
            mv "$tmp_pjson" "$pjson"
        fi
    fi
    quiet_main_menu "$pjson"
}

# Nothing in front of the main menu: no "Updated to version ..." page, no expansion advert.
quiet_main_menu() {
    local bin info
    command -v python3 >/dev/null 2>&1 || return 0
    bin="$(find_factorio_bin 2>/dev/null)" || return 0
    info="$(dirname "$bin")/../../data/base/info.json"
    [[ -f "$info" ]] || return 0
    python3 - "$1" "$info" <<'PY' || true
import json, os, sys
path, info = sys.argv[1:3]
try:
    data = json.load(open(path, encoding="utf-8"))
    version = json.load(open(info, encoding="utf-8"))["version"]
except (OSError, ValueError, KeyError):
    sys.exit(0)
last = data.get("last-played-version") or {}
if last.get("game_version") == version and data.get("hide-advert") == "true":
    sys.exit(0)
data["last-played-version"] = {"game_version": version, "build_version": 0,
                               "build_mode": "steam", "platform": "linux64"}
data["hide-advert"] = "true"
with open(path + ".tmp", "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
os.replace(path + ".tmp", path)
PY
}

# Port player 1 hosts the game on (Factorio picks a random one when --host gets none).
COUCH_GAME_PORT="${COUCH_GAME_PORT:-34197}"
COUCH_UDP_PORT="${COUCH_UDP_PORT:-34300}"
# Fixed port the joining game connects to; port-relay.py passes it on to the host.
COUCH_RELAY_PORT="${COUCH_RELAY_PORT:-34198}"
# Port the host actually opened, read from its log ("Hosting game at IP ADDR:({0.0.0.0:N})").
# Factorio ignores --port with --host and picks a random port, so clients must look it up.
host_port_from_log() {
    local port
    port="$(grep -oE 'Hosting game at IP ADDR:\(\{[^}]*:[0-9]+\}\)' "$1" 2>/dev/null \
        | tail -n 1 | grep -oE '[0-9]+\}\)$' | tr -d '})' || true)"
    if [[ "$port" =~ ^[0-9]+$ ]]; then echo "$port"; else echo "$COUCH_GAME_PORT"; fi
}

# Which side each controller brand gets: first in this list = left (player 1). "Same brand,
# same side, every time" (#24). Change the order here to swap sides.
COUCH_SEAT_ORDER="${COUCH_SEAT_ORDER:-playstation xbox 8bitdo other}"

# Brand of a controller from its USB/Bluetooth vendor id and name. The name goes first for
# 8BitDo, because those pads report another maker's id in some modes.
pad_brand() {
    local vendor="$1" name="$2"
    case "$name" in *8[Bb]it[Dd]o*) echo 8bitdo; return ;; esac
    case "$vendor" in
        2dc8) echo 8bitdo ;;
        054c) echo playstation ;;
        045e) echo xbox ;;
        *)    echo other ;;
    esac
}

# Real game controllers in seat order, one per line: "<event node> <brand> <name>".
# Steam's own virtual pads (vendor 28de: Steam Input and the Deck's built-in controls) are
# left out, the same rule PartyDeck uses (pad_filter_type NoSteamInput). Two pads of the
# same brand are ordered by their unique id, not by which one connected first.
list_pads() {
    local -x LD_PRELOAD=""      # Steam's overlay makes every small command below slow
    local sys="${COUCH_SYS_INPUT:-/sys/class/input}"
    local ev node name vendor uniq props real brand rank b i
    for ev in "$sys"/event*; do
        [[ -e "$ev" ]] || continue
        node="$(basename "$ev")"
        vendor="$(cat "$ev/device/id/vendor" 2>/dev/null || echo 0000)"
        [[ "$vendor" == "28de" ]] && continue
        # Virtual devices (gamescope, uinput, ...) appear while the game runs; only count real ones.
        # (Bluetooth pads live under virtual/misc/uhid and are real.)
        real="$(readlink -f "$ev" 2>/dev/null)"
        [[ "$real" == */devices/virtual/* && "$real" != */virtual/misc/uhid/* ]] && continue
        props="$(udevadm info -q property -n "/dev/input/$node" 2>/dev/null || true)"
        [[ "$props" == *"ID_INPUT_JOYSTICK=1"* ]] || continue
        name="$(cat "$ev/device/name" 2>/dev/null || true)"
        uniq="$(cat "$ev/device/uniq" 2>/dev/null || true)"
        [[ -n "$uniq" ]] || uniq="$(cat "$ev/device/phys" 2>/dev/null || true)"
        brand="$(pad_brand "$vendor" "$name")"
        rank=9; i=0
        for b in $COUCH_SEAT_ORDER; do
            [[ "$b" == "$brand" ]] && rank=$i
            i=$(( i + 1 ))
        done
        printf '%s\t%s\t%s\t%s\t%s\n' "$rank" "${uniq:--}" "$node" "$brand" "$name"
    done | sort -t $'\t' -k1,1n -k2,2 -k3,3V | cut -f3- | tr '\t' ' '
}

# Number of real game controllers plugged in. Prints 0 when nothing can be read.
count_pads() {
    # Test hook: tests/session_watch_test.sh fakes the controller count.
    if [[ -n "${COUCH_FAKE_PADS_FILE:-}" ]]; then cat "$COUCH_FAKE_PADS_FILE"; return 0; fi
    list_pads | wc -l | tr -d ' '
}

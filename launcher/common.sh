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
COUCH_AUTOSAVE_INTERVAL="${COUCH_AUTOSAVE_INTERVAL:-10}"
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

# Compute per-player UI scale based on player index, total players, and TV output resolution.
# Matches docs/DESIGN.md (#5):
# - 1080p output (default): P1=1.0 (1920x540), P2/P3=1.0 in 2p (1920x540) or 0.75 in 3p (960x540).
# - 4k output: all players get at least 1920x1080 -> 1.0 (or 1.25 if desired).
ui_scale_for_player() {
    local player_idx="$1"
    local total_players="$2"

    # Allow explicit tile-width-based override (e.g. from PartyDeck wrapper)
    if [[ -n "${COUCH_UI_SCALE:-}" ]]; then
        printf '%s\n' "$COUCH_UI_SCALE"
        return 0
    fi

    if [[ "$COUCH_RESOLUTION" == "4k" ]]; then
        printf '1.0\n'
        return 0
    fi

    if [[ "$total_players" -ge 3 && "$player_idx" -ge 2 ]]; then
        printf '0.75\n'
    else
        printf '1.0\n'
    fi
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
    local total_players="$2"
    local pdir="$COUCH_PLAYERS_DIR/p$player_idx"
    local pdata="$pdir/data"
    local cfg="$pdir/config.ini"
    local pjson="$pdata/player-data.json"
    local scale
    scale="$(ui_scale_for_player "$player_idx" "$total_players")"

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
}

# Number of real game controllers plugged in. Steam's own virtual pads (vendor 28de:
# Steam Input and the Deck's built-in controls) are not counted, the same rule PartyDeck
# uses (pad_filter_type NoSteamInput). Prints 0 when nothing can be read.
# Port player 1 hosts the game on (Factorio picks a random one when --host gets none).
COUCH_GAME_PORT="${COUCH_GAME_PORT:-34197}"
COUCH_UDP_PORT="${COUCH_UDP_PORT:-34300}"
# Port the host actually opened, read from its log ("Hosting game at IP ADDR:({0.0.0.0:N})").
# Factorio ignores --port with --host and picks a random port, so clients must look it up.
host_port_from_log() {
    local port
    port="$(grep -oE 'Hosting game at IP ADDR:\(\{[^}]*:[0-9]+\}\)' "$1" 2>/dev/null \
        | tail -n 1 | grep -oE '[0-9]+\}\)$' | tr -d '})' || true)"
    if [[ "$port" =~ ^[0-9]+$ ]]; then echo "$port"; else echo "$COUCH_GAME_PORT"; fi
}

count_pads() {
    local n=0 ev name vendor props real
    # Test hook: tests/session_watch_test.sh fakes the controller count.
    if [[ -n "${COUCH_FAKE_PADS_FILE:-}" ]]; then cat "$COUCH_FAKE_PADS_FILE"; return 0; fi
    for ev in /sys/class/input/event*; do
        [[ -e "$ev" ]] || continue
        name="$(basename "$ev")"
        vendor="$(cat "$ev/device/id/vendor" 2>/dev/null || echo 0000)"
        [[ "$vendor" == "28de" ]] && continue
        # Virtual devices (gamescope, uinput, ...) appear while the game runs; only count real ones.
        # (Bluetooth pads live under virtual/misc/uhid and are real.)
        real="$(readlink -f "$ev" 2>/dev/null)"
        [[ "$real" == */devices/virtual/* && "$real" != */virtual/misc/uhid/* ]] && continue
        props="$(udevadm info -q property -n "/dev/input/$name" 2>/dev/null || true)"
        [[ "$props" == *"ID_INPUT_JOYSTICK=1"* ]] && n=$(( n + 1 ))
    done
    printf '%s\n' "$n"
}

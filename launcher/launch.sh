#!/usr/bin/env bash
# Main multi-client launcher + host handover supervisor (#1, #8, #10).
#
# Usage:
#   ./launch.sh [--players 1|2] [--new] [--mode host|headless] [--resolution 1080p|4k] [--dry-run]
#
# Player 1 hosts by default (--host <save>); players 2..N join via --mp-connect 127.0.0.1.
# When the host triggers "Leave & Handover" in couch-coop, this script detects the
# race-free signal file written after blocking game.auto_save("couch-handover"), closes
# player 1, promotes player 2 to host, and reconnects remaining players.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/saves.sh"

PLAYERS=2
ACTION="continue"
MODE="host"
DRY_RUN=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --players)    PLAYERS="$2"; shift 2 ;;
        --new)        ACTION="new"; shift ;;
        --continue)   ACTION="continue"; shift ;;
        --mode)       MODE="$2"; shift 2 ;;
        --resolution) COUCH_RESOLUTION="$2"; shift 2 ;;
        --dry-run)    DRY_RUN=1; shift ;;
        -h|--help)
            echo "Usage: $0 [--players 1|2] [--new|--continue] [--mode host|headless] [--resolution 1080p|4k] [--dry-run]"
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

if [[ "$PLAYERS" -lt 1 || "$PLAYERS" -gt 2 ]]; then
    echo "ERROR: --players must be 1 or 2 (got $PLAYERS)" >&2
    exit 1
fi

SERVER_SETTINGS="$SCRIPT_DIR/server-settings.json"
FACTORIO_BIN="$(find_factorio_bin)"

# Prepare all player configs (re-enforcing seamless borderless & controller settings)
for (( i=1; i<=PLAYERS; i++ )); do
    ensure_player_env "$i"
done

# Non-destructive merge with regular saves and mirror into each player's saves/ folder
sync_saves_before_launch "$PLAYERS"

# Sync bundled couch-coop mod into $COUCH_MODS_DIR if present in repo
REPO_MOD_DIR="$(cd "$SCRIPT_DIR/.." && pwd)/mod/couch-coop"
if [[ -d "$REPO_MOD_DIR" ]]; then
    rm -rf "$COUCH_MODS_DIR/couch-coop"
    cp -r "$REPO_MOD_DIR" "$COUCH_MODS_DIR/couch-coop"
fi

SAVE_FILE="$(resolve_save "$ACTION")"
remember_world "$SAVE_FILE"
echo "[launcher] Binary:  $FACTORIO_BIN"
echo "[launcher] Players: $PLAYERS (mode=$MODE, res=$COUCH_RESOLUTION)"
echo "[launcher] Save:    $SAVE_FILE"

if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "[launcher] Dry run complete."
    exit 0
fi

# Steam binary needs SteamAppId=427520 to avoid Steam restart exit.
export SteamAppId=427520

declare -A PIDS=()
HEADLESS_PID=""

cleanup_all() {
    local pid
    for pid in "${PIDS[@]:-}"; do
        [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true
    done
    if [[ -n "$HEADLESS_PID" ]]; then
        kill -INT "$HEADLESS_PID" 2>/dev/null || true
    fi
    wait 2>/dev/null || true
}
trap cleanup_all EXIT INT TERM

wait_for_host_ready() {
    local log_file="$1"
    local timeout_s="${2:-30}"
    local elapsed=0
    while (( elapsed < timeout_s * 2 )); do
        if [[ -f "$log_file" ]] && grep -q "Hosting game at" "$log_file" 2>/dev/null; then
            return 0
        fi
        sleep 0.5
        elapsed=$(( elapsed + 1 ))
    done
    echo "[launcher] ERROR: timed out waiting for host to listen in $log_file" >&2
    return 1
}

clear_signals() {
    local idx
    for (( idx=1; idx<=2; idx++ )); do
        rm -f "$COUCH_PLAYERS_DIR/p${idx}/data/script-output/couch-handover-ready.txt" \
              "$COUCH_PLAYERS_DIR/p${idx}/data/script-output/couch-quit-ready.txt"
    done
}

start_session() {
    local host_idx="$1"
    local save_path="$2"
    shift 2
    local active_players=("$@")

    clear_signals
    PIDS=()

    if [[ "$MODE" == "headless" ]]; then
        local srv_log="$COUCH_STATE_DIR/headless-server.log"
        rm -f "$srv_log"
        "$FACTORIO_BIN" \
            --config "$COUCH_PLAYERS_DIR/p1/config.ini" \
            --start-server "$save_path" \
            --port "$COUCH_GAME_PORT" \
            --server-settings "$SERVER_SETTINGS" \
            --console-log "$srv_log" &
        HEADLESS_PID=$!
        wait_for_host_ready "$srv_log" 30

        local p
        for p in "${active_players[@]}"; do
            "$FACTORIO_BIN" \
                --config "$COUCH_PLAYERS_DIR/p${p}/config.ini" \
                --mp-connect "127.0.0.1:$COUCH_GAME_PORT" &
            PIDS[$p]=$!
        done
    else
        local host_log="$COUCH_PLAYERS_DIR/p${host_idx}/data/factorio-current.log"
        rm -f "$host_log"
        echo "[launcher] Starting Player $host_idx as host with $save_path"
        "$FACTORIO_BIN" \
            --config "$COUCH_PLAYERS_DIR/p${host_idx}/config.ini" \
            --host "$save_path" \
            --port "$COUCH_GAME_PORT" \
            --server-settings "$SERVER_SETTINGS" &
        PIDS[$host_idx]=$!

        wait_for_host_ready "$host_log" 30
        local host_port
        host_port="$(host_port_from_log "$host_log")"

        local p
        for p in "${active_players[@]}"; do
            [[ "$p" -eq "$host_idx" ]] && continue
            echo "[launcher] Connecting Player $p to 127.0.0.1"
            "$FACTORIO_BIN" \
                --config "$COUCH_PLAYERS_DIR/p${p}/config.ini" \
                --mp-connect "127.0.0.1:$host_port" &
            PIDS[$p]=$!
        done
    fi
}

stop_clients() {
    local p
    for p in "${!PIDS[@]}"; do
        kill "${PIDS[$p]}" 2>/dev/null || true
    done
    for p in "${!PIDS[@]}"; do
        wait "${PIDS[$p]}" 2>/dev/null || true
    done
    PIDS=()
}

# Build initial active player list: 1 [2]
ACTIVE_PLAYERS=()
for (( i=1; i<=PLAYERS; i++ )); do
    ACTIVE_PLAYERS+=("$i")
done

CURRENT_HOST=1
CURRENT_SAVE="$SAVE_FILE"

while (( ${#ACTIVE_PLAYERS[@]} > 0 )); do
    start_session "$CURRENT_HOST" "$CURRENT_SAVE" "${ACTIVE_PLAYERS[@]}"

    HANDOVER_REQUESTED=0
    HANDOVER_SIG_MTIME=0
    QUIT_REQUESTED=0

    # Supervise session: watch host process + handover/quit signal files
    while true; do
        local_out="$COUCH_PLAYERS_DIR/p${CURRENT_HOST}/data/script-output"

        if [[ -f "$local_out/couch-quit-ready.txt" ]]; then
            echo "[launcher] Clean Save & Quit signal received."
            QUIT_REQUESTED=1
            break
        fi

        if [[ -f "$local_out/couch-handover-ready.txt" ]]; then
            leaving_idx="$(sed -n 's/^player_index=\([0-9]*\).*/\1/p' "$local_out/couch-handover-ready.txt" | head -n1)"
            leaving_idx="${leaving_idx:-$CURRENT_HOST}"
            if (( leaving_idx != CURRENT_HOST )); then
                echo "[launcher] Non-host Player $leaving_idx left; closing only that client."
                rm -f "$local_out/couch-handover-ready.txt"
                if [[ -n "${PIDS[$leaving_idx]:-}" ]]; then
                    kill "${PIDS[$leaving_idx]}" 2>/dev/null || true
                    wait "${PIDS[$leaving_idx]}" 2>/dev/null || true
                    unset 'PIDS[$leaving_idx]'
                fi
                NEXT_ACTIVE=()
                for p in "${ACTIVE_PLAYERS[@]}"; do
                    [[ "$p" -eq "$leaving_idx" ]] && continue
                    NEXT_ACTIVE+=("$p")
                done
                ACTIVE_PLAYERS=("${NEXT_ACTIVE[@]}")
                continue
            fi
            echo "[launcher] Host handover signal received from Player $CURRENT_HOST."
            HANDOVER_SIG_MTIME="$(file_mtime "$local_out/couch-handover-ready.txt")"
            HANDOVER_REQUESTED=1
            break
        fi

        if [[ "$MODE" == "host" ]] && ! kill -0 "${PIDS[$CURRENT_HOST]}" 2>/dev/null; then
            echo "[launcher] Host Player $CURRENT_HOST exited."
            break
        fi

        if [[ "$MODE" == "headless" ]]; then
            any_alive=0
            for p in "${ACTIVE_PLAYERS[@]}"; do
                if kill -0 "${PIDS[$p]}" 2>/dev/null; then
                    any_alive=1
                    break
                fi
            done
            if (( any_alive == 0 )); then
                echo "[launcher] All clients exited; shutting down headless server cleanly."
                break
            fi
        fi

        sleep 0.5
    done

    stop_clients
    sync_host_saves_to_canonical "$CURRENT_HOST"

    if [[ "$QUIT_REQUESTED" -eq 1 ]]; then
        break
    fi

    if [[ "$HANDOVER_REQUESTED" -eq 1 && "$MODE" == "host" ]]; then
        # Remove departing host from active list
        NEXT_PLAYERS=()
        for p in "${ACTIVE_PLAYERS[@]}"; do
            [[ "$p" -eq "$CURRENT_HOST" ]] && continue
            NEXT_PLAYERS+=("$p")
        done
        ACTIVE_PLAYERS=("${NEXT_PLAYERS[@]}")

        if (( ${#ACTIVE_PLAYERS[@]} == 0 )); then
            echo "[launcher] No remaining players after handover; exiting."
            break
        fi

        OLD_HOST="$CURRENT_HOST"
        CURRENT_HOST="${ACTIVE_PLAYERS[0]}"
        CURRENT_SAVE="$(resolve_save handover "$OLD_HOST" "$HANDOVER_SIG_MTIME")"
        echo "[launcher] Handing over host to Player $CURRENT_HOST with $CURRENT_SAVE"
        continue
    fi

    break
done

echo "[launcher] Session ended cleanly."

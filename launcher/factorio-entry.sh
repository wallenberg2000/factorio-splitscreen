#!/usr/bin/env bash
# Started from Factorio's own Steam tile. Its launch options are
#     <COUCH_HOME>/start.sh %command%
# and start.sh runs this script with Steam's command for Factorio as arguments.
#   0-1 controllers plugged in -> normal Factorio, exactly as without this project.
#   2-3 controllers            -> split screen (join screen: everyone presses A, then Start).
# Anything unexpected falls back to normal Factorio.

set -uo pipefail
LAUNCHER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export COUCH_HOME="${COUCH_HOME:-$HOME/factorio-splitscreen}"
mkdir -p "$COUCH_HOME/state" 2>/dev/null
LOG="$COUCH_HOME/state/launch.log"
log() { printf '[entry %s] %s\n' "$(date '+%F %T')" "$*" >> "$LOG" 2>/dev/null; }

# Keep the log small.
if [[ -f "$LOG" ]] && (( $(wc -l < "$LOG") > 2000 )); then
    tail -n 500 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
fi

pads=0
if ( source "$LAUNCHER_DIR/common.sh" ) >/dev/null 2>&1; then
    # shellcheck disable=SC1091
    pads="$(source "$LAUNCHER_DIR/common.sh" >/dev/null 2>&1; count_pads 2>/dev/null || echo 0)"
fi
[[ "$pads" =~ ^[0-9]+$ ]] || pads=0
log "Factorio tile started; $pads controller(s) plugged in."

# The "Factorio (Normal)" shortcut asks for regular Factorio (marker under 2 minutes old).
FORCE="$COUCH_HOME/state/force-normal"
force_normal=0
if [[ -f "$FORCE" ]]; then
    t="$(cat "$FORCE" 2>/dev/null)"
    rm -f "$FORCE"
    if [[ "$t" =~ ^[0-9]+$ ]] && (( $(date +%s) - t < 120 )); then
        force_normal=1
        log "Started from the Factorio (Normal) shortcut."
    fi
fi

if (( pads >= 2 && force_normal == 0 )) && [[ -x "$LAUNCHER_DIR/gaming-mode.sh" ]]; then
    log "Starting split screen."
    exec "$LAUNCHER_DIR/gaming-mode.sh"
fi

# Normal Factorio. Check for an update in the background so the game is never delayed.
if [[ -x "$LAUNCHER_DIR/update.sh" ]]; then
    nohup "$LAUNCHER_DIR/update.sh" >> "$LOG" 2>&1 < /dev/null &
fi
log "Starting normal Factorio."
exec "$@"

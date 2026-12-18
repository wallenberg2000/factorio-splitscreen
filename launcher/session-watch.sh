#!/usr/bin/env bash
# Runs next to an open PartyDeck session (started by gaming-mode.sh). Two jobs:
#  1. A controller is plugged in (or reconnects) mid-game: tell the host to save
#     ("couch-rejoin" by UDP to the couch-coop mod). Every player then closes, and
#     gaming-mode.sh reopens the join screen, where everyone presses A, then Start.
#  2. All players have quit: close the PartyDeck session, so Steam goes back to the
#     library instead of leaving PartyDeck's menu on screen.
# Usage: session-watch.sh <kwin session pid>

set -uo pipefail
KWIN_PID="$1"
LAUNCHER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$LAUNCHER_DIR/common.sh"
set +e

log() { printf '[session-watch %s] %s\n' "$(date +%H:%M:%S)" "$*" >> "$COUCH_STATE_DIR/launch.log"; }

game_running() { pgrep -f "factorio-splitscreen/players/p[0-9]/config.ini" >/dev/null 2>&1; }

end_session() {
    log "Closing PartyDeck session ($1)."
    kill "$KWIN_PID" 2>/dev/null
    sleep 3
    kill -9 "$KWIN_PID" 2>/dev/null
    exit 0
}

seen_game=0
baseline=-1
more_polls=0
sent=0
idle_polls=0

while kill -0 "$KWIN_PID" 2>/dev/null; do
    sleep 2
    if game_running; then
        idle_polls=0
        pads="$(count_pads)"
        if (( seen_game == 0 )); then
            seen_game=1
            baseline="$pads"
            log "Game running; $pads controller(s) plugged in, $(cat "$COUCH_STATE_DIR/session-players" 2>/dev/null || echo '?') player(s)."
        fi
        # A controller that leaves lowers the baseline, so plugging it back in counts as new.
        (( pads < baseline )) && baseline="$pads"
        if (( sent == 0 && pads > baseline && pads <= 3 )); then
            more_polls=$(( more_polls + 1 ))
            # Wait about 4 s so a Bluetooth pad has finished connecting.
            if (( more_polls >= 2 )); then
                log "Controller added ($baseline -> $pads): asking the host to save and reopen the join screen."
                printf 'couch-rejoin' > "/dev/udp/127.0.0.1/$COUCH_UDP_PORT" 2>/dev/null
                sent=1
            fi
        else
            more_polls=0
        fi
    elif (( seen_game == 1 )); then
        idle_polls=$(( idle_polls + 1 ))
        if [[ -f "$COUCH_STATE_DIR/rejoin-requested" ]]; then
            (( idle_polls >= 1 )) && end_session "rejoin"
        # A host handover restarts Factorio within a few seconds; only a longer gap means
        # everyone has quit.
        elif (( idle_polls >= 6 )); then
            end_session "everyone quit"
        fi
    fi
done
exit 0

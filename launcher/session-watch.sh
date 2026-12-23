#!/usr/bin/env bash
# Runs next to an open PartyDeck session (started by gaming-mode.sh). Two jobs:
#  1. The second controller comes back mid-game: tell the host to save ("couch-rejoin" by
#     UDP to the couch-coop mod). Both games then close, and gaming-mode.sh reopens split
#     screen in the same world. Two players only: a third controller is ignored (#29).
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

SECONDS=100   # so the first request is never held back
seen_game=0
baseline=-1
more_polls=0
sent_at=0
idle_polls=0

while kill -0 "$KWIN_PID" 2>/dev/null; do
    # Both players' wrappers have finished: back to Steam at once, not after a look at
    # PartyDeck's own menu.
    for (( i=0; i<4; i++ )); do
        sleep 0.5
        if (( seen_game == 1 )) && [[ -f "$COUCH_STATE_DIR/games-started" ]] \
            && ! compgen -G "$COUCH_STATE_DIR/alive-p*" >/dev/null; then
            [[ -f "$COUCH_STATE_DIR/rejoin-requested" ]] && end_session "rejoin"
            end_session "everyone quit"
        fi
    done
    if game_running; then
        idle_polls=0
        pads="$(count_pads)"
        if (( seen_game == 0 )); then
            seen_game=1
            baseline="$pads"
            log "Game running; $pads controller(s) plugged in."
        fi
        # A controller that leaves lowers the baseline, so plugging it back in counts as new.
        (( pads < baseline )) && baseline="$pads"
        # Not answered within 20 s (the mod was just saving, or the world was loading): ask again.
        # With seats.py a returning controller just works again.
        if [[ ! -f "$COUCH_STATE_DIR/seats-active" ]] \
            && (( baseline < 2 && pads > baseline && SECONDS - sent_at >= 20 )); then
            more_polls=$(( more_polls + 1 ))
            # Wait about 4 s so a Bluetooth pad has finished connecting.
            if (( more_polls >= 2 )); then
                host="$(cat "$COUCH_STATE_DIR/host-player" 2>/dev/null)"
                if [[ ! -d "$COUCH_STATE_DIR/host-claim" ]]; then
                    log "Controller added ($baseline -> $pads) on the main menu."
                    touch "$COUCH_STATE_DIR/rejoin-requested"
                    end_session "rejoin"
                fi
                log "Controller added ($baseline -> $pads): asking player ${host:-1} to save and reopen."
                printf 'couch-rejoin' > "/dev/udp/127.0.0.1/$(( COUCH_UDP_PORT + ${host:-1} ))" 2>/dev/null
                sent_at=$SECONDS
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

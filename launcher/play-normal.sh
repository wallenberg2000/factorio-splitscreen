#!/usr/bin/env bash
# "Factorio (Normal)" Steam shortcut: start regular Factorio even when controllers are
# plugged in. Leaves a marker for factorio-entry.sh, then asks Steam to start Factorio
# itself, so cloud saves, playtime and achievements work as usual.
COUCH_HOME="${COUCH_HOME:-$HOME/factorio-splitscreen}"
mkdir -p "$COUCH_HOME/state"
date +%s > "$COUCH_HOME/state/force-normal"
if command -v steam >/dev/null 2>&1; then
    steam steam://rungameid/427520 >/dev/null 2>&1 &
else
    xdg-open steam://rungameid/427520 >/dev/null 2>&1 &
fi
# Give Steam a moment to take the request before this shortcut ends.
sleep 3

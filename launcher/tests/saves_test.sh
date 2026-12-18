#!/usr/bin/env bash
# Tests for launcher/saves.sh: Continue after a crash, and picking the right save on a
# host handover. Pure bash, no Factorio needed. Uses a throwaway COUCH_HOME.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export COUCH_HOME="$TMP/home"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/../saves.sh"

fail=0
check() { # name expected actual
    if [[ "$2" == "$3" ]]; then echo "  [OK] $1"; else echo "  [FAIL] $1: expected $2, got $3" >&2; fail=1; fi
}
mk() { # path age_in_seconds
    mkdir -p "$(dirname "$1")"
    : > "$1"
    touch -d "@$(( NOW - $2 ))" "$1"
}

NOW="$(date +%s)"
S="$COUCH_SAVES_DIR"
P="$COUCH_PLAYERS_DIR"

echo "latest_save"
mk "$S/world-old.zip" 3600
mk "$S/_autosave1.zip" 1800
check "picks newest in shared folder" "$S/_autosave1.zip" "$(latest_save)"
mk "$P/p1/data/saves/_autosave2.zip" 60
check "after a crash, finds the host's newer autosave" "$P/p1/data/saves/_autosave2.zip" "$(latest_save)"
mk "$P/p1/data/saves/_autosave3.tmp.zip" 1
check "ignores half-written .tmp.zip" "$P/p1/data/saves/_autosave2.zip" "$(latest_save)"

echo "handover_save"
H="_autosave-couch-handover.zip"
mk "$S/$H" 86400                      # leftover from yesterday's session
SIG=$(( NOW - 5 ))
check "no fresh handover save: falls back to newest save" "$P/p1/data/saves/_autosave2.zip" \
    "$(resolve_save handover 1 "$SIG" 2>/dev/null)"
mk "$P/p1/data/saves/$H" 6            # written by the departing host just now
check "uses the departing host's own fresh save" "$P/p1/data/saves/$H" "$(resolve_save handover 1 "$SIG" 2>/dev/null)"
mk "$P/p2/data/saves/$H" 6
check "prefers the departing host over other players" "$P/p1/data/saves/$H" "$(resolve_save handover 1 "$SIG" 2>/dev/null)"
rm "$P/p1/data/saves/$H"
check "falls back to another player's fresh copy" "$P/p2/data/saves/$H" "$(resolve_save handover 1 "$SIG" 2>/dev/null)"
rm "$P/p2/data/saves/$H"
mk "$S/$H" 3
check "shared copy is fine when fresh" "$S/$H" "$(resolve_save handover 1 "$SIG" 2>/dev/null)"

if (( fail )); then echo "=== saves tests FAILED ===" >&2; exit 1; fi
echo "=== saves tests PASSED ==="

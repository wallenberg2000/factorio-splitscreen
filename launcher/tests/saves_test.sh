#!/usr/bin/env bash
# Tests for launcher/saves.sh: Continue after a crash, and picking the right save on a
# host handover. Pure bash, no Factorio needed. Uses a throwaway COUCH_HOME.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export COUCH_HOME="$TMP/home"
export COUCH_VANILLA_DIR="$TMP/vanilla"
export COUCH_VANILLA_SAVES_DIR="$TMP/vanilla/saves"
export COUCH_VANILLA_PLAYER_DATA="$TMP/vanilla/player-data.json"
export COUCH_SYNC_VANILLA_SAVES=1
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

echo "shared_saves_sync"
check "autosave interval defaults to 5 minutes" "5" "$COUCH_AUTOSAVE_INTERVAL"
V="$COUCH_VANILLA_SAVES_DIR"
mkdir -p "$V"
mk "$V/my-solo-base.zip" 120
printf 'solo-autosave' > "$V/_autosave1.zip"
touch -d "@$(( NOW - 10 ))" "$V/_autosave1.zip"
printf 'coop-autosave' > "$S/_autosave1.zip"
touch -d "@$(( NOW - 2 ))" "$S/_autosave1.zip"
printf 'solo-newer' > "$V/shared-world.zip"
touch -d "@$(( NOW - 30 ))" "$V/shared-world.zip"
printf 'couch-older' > "$S/shared-world.zip"
touch -d "@$(( NOW - 300 ))" "$S/shared-world.zip"
mk "$S/tonights-coop.zip" 20
mk "$S/_autosave-couch-quit.zip" 15
mk "$S/_autosave-couch-rejoin.zip" 10

sync_saves_before_launch 2
check "pulls solo save into couch saves" "yes" "$([[ -f "$S/my-solo-base.zip" ]] && echo yes || echo no)"
check "mirrors solo save into p1" "yes" "$([[ -f "$P/p1/data/saves/my-solo-base.zip" ]] && echo yes || echo no)"
check "mirrors solo save into p2" "yes" "$([[ -f "$P/p2/data/saves/my-solo-base.zip" ]] && echo yes || echo no)"
check "hard-links mirrored saves (same inode, 0 extra space)" "yes" "$([[ "$S/my-solo-base.zip" -ef "$P/p2/data/saves/my-solo-base.zip" ]] && echo yes || echo no)"
check "mirrors coop save into p2" "yes" "$([[ -f "$P/p2/data/saves/tonights-coop.zip" ]] && echo yes || echo no)"
check "pushes coop save into vanilla saves" "yes" "$([[ -f "$V/tonights-coop.zip" ]] && echo yes || echo no)"
check "pushes explicit couch-quit save into vanilla saves" "yes" "$([[ -f "$V/_autosave-couch-quit.zip" ]] && echo yes || echo no)"
check "newer-wins preserves newer vanilla content" "solo-newer" "$(cat "$S/shared-world.zip")"
check "keeps solo _autosave1.zip untouched by coop" "solo-autosave" "$(cat "$V/_autosave1.zip")"
check "keeps coop _autosave1.zip untouched by solo" "coop-autosave" "$(cat "$S/_autosave1.zip")"
check "keeps internal handover save out of vanilla" "no" "$([[ -f "$V/$H" ]] && echo yes || echo no)"
check "keeps internal rejoin save out of vanilla" "no" "$([[ -f "$V/_autosave-couch-rejoin.zip" ]] && echo yes || echo no)"

echo "deletion_propagation"
rm "$V/my-solo-base.zip"
sync_saves_before_launch 2
check "deleted solo save removed from couch saves (no zombie)" "no" "$([[ -f "$S/my-solo-base.zip" ]] && echo yes || echo no)"
check "deleted solo save removed from p1" "no" "$([[ -f "$P/p1/data/saves/my-solo-base.zip" ]] && echo yes || echo no)"
check "deleted solo save removed from p2" "no" "$([[ -f "$P/p2/data/saves/my-solo-base.zip" ]] && echo yes || echo no)"
check "deleted solo save does not come back in vanilla" "no" "$([[ -f "$V/my-solo-base.zip" ]] && echo yes || echo no)"
# Wiping a couch save must NEVER delete the user's vanilla save
rm "$S/tonights-coop.zip"
sync_saves_before_launch 2
check "missing couch save never deletes vanilla save" "yes" "$([[ -f "$V/tonights-coop.zip" ]] && echo yes || echo no)"

echo "sync_host_saves_to_canonical"
printf 'host-manual' > "$P/p1/data/saves/manual-coop.zip"
touch -d "@$(( NOW - 5 ))" "$P/p1/data/saves/manual-coop.zip"
sync_host_saves_to_canonical 1
check "host manual save copied to canonical" "host-manual" "$(cat "$S/manual-coop.zip")"
check "host manual save copied to vanilla" "host-manual" "$(cat "$V/manual-coop.zip")"

echo "player_username"
printf '{"service-username": "dr2k"}\n' > "$COUCH_VANILLA_PLAYER_DATA"
check "P1 aligns with vanilla username" "dr2k" "$(player_username 1)"
check "P2 stays Player2" "Player2" "$(player_username 2)"
COUCH_SYNC_VANILLA_SAVES=0
check "P1 falls back when vanilla sync disabled" "Player1" "$(player_username 1)"

echo "quit_saves_per_world"
COUCH_SYNC_VANILLA_SAVES=1
Q="_autosave-couch-quit.zip"
rm -rf "$S" "$P" "$V" "$COUCH_STATE_DIR"; mkdir -p "$S" "$P/p1/data/saves" "$P/p2/data/saves" "$V"
AGE=100
quit_world() { # file that was loaded, content, seat of the host
    remember_world "$1"
    printf '%s' "$2" > "$P/p$3/data/saves/tmpquit"
    touch -d "@$(( NOW - AGE ))" "$P/p$3/data/saves/tmpquit"; AGE=$(( AGE - 10 ))
    mv -f "$P/p$3/data/saves/tmpquit" "$P/p$3/data/saves/$Q"
    sync_host_saves_to_canonical "$3" 2>/dev/null; sync_saves_before_launch 2>/dev/null
}
printf 'old-quit' > "$S/$Q"; touch -d "@$(( NOW - 5000 ))" "$S/$Q"
printf 'own-save' > "$S/A.zip"; touch -d "@$(( NOW - 4000 ))" "$S/A.zip"
sync_saves_before_launch
quit_world "$S/A.zip" A1 1
quit_world "$S/B.zip" B1 2
quit_world "$S/A (split screen).zip" A2 1
for d in "$S" "$P/p1/data/saves" "$P/p2/data/saves" "$V"; do
    check "A is newest in ${d#"$TMP"/}" A2 "$(cat "$d/A (split screen).zip" 2>/dev/null)"
    check "B is kept in ${d#"$TMP"/}" B1 "$(cat "$d/B (split screen).zip" 2>/dev/null)"
done
check "own named save is untouched" own-save "$(cat "$S/A.zip")"
check "older quit save is kept" old-quit "$(cat "$S/$Q")"
check "no double suffix" no "$([[ -f "$S/A (split screen) (split screen).zip" ]] && echo yes || echo no)"
remember_world "$S/_autosave3.zip"
check "unnamed autosave gets a new name" yes "$([[ "$(cat "$COUCH_STATE_DIR/world-name")" == world-* ]] && echo yes || echo no)"
remember_world "$S/B.zip"; remember_world "$S/_autosave-couch-handover.zip"
check "handover keeps the world's name" B "$(cat "$COUCH_STATE_DIR/world-name")"
printf 'crash' > "$P/p1/data/saves/new"; mv -f "$P/p1/data/saves/new" "$P/p1/data/saves/$Q"
sync_saves_before_launch 2>/dev/null
check "crash before renaming: found at next launch" crash "$(cat "$S/B (split screen).zip")"

if (( fail )); then echo "=== saves tests FAILED ===" >&2; exit 1; fi
echo "=== saves tests PASSED ==="

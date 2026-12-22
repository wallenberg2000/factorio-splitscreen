#!/usr/bin/env bash
# Tests partydeck/wrapper.sh with a fake Factorio: who hosts, who joins, leaving, quitting,
# going back to the menu. No Factorio needed.
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
export COUCH_HOME="$T/home" COUCH_VANILLA_DIR="$T/vanilla" COUCH_POLL=0.2 STARTS="$T/starts"
export FACTORIO_BIN="$T/factorio" GseSavePath=""
S="$COUCH_HOME/state"; P="$COUCH_HOME/players"
FAIL=0
ok()  { echo "  [OK] $*"; }
bad() { echo "  [FAIL] $*"; FAIL=1; }
is()  { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1: expected '$2', got '$3'"; fi; }

# The fake game obeys commands written to players/pN/data/cmd.
cat > "$FACTORIO_BIN" <<'GAME'
#!/usr/bin/env bash
cfg="$2"; shift 2
d="$(sed -n 's/^write-data=//p' "$cfg")"; n="$(basename "$(dirname "$cfg")")"
log="$d/factorio-current.log"; out="$d/script-output"; mkdir -p "$out"
echo "$n $1 $(basename "${2:-}")" >> "$STARTS"
echo "Factorio initialised" > "$log"
trap 'exit 0' TERM
hosting() { echo "1 Loading map $1: 5 bytes." >> "$log"; echo "1 Hosting game at IP ADDR:({0.0.0.0:5${n#p}001})" >> "$log"; }
[[ "$1" == "--create" ]] && { echo new > "$2"; exit 0; }
[[ "$1" == "--host" ]] && hosting "$2"
# Saving the map for a joining player also leaves InGame for a moment; that is not the menu.
[[ "$1" == "--host" ]] && echo "ServerMultiplayerManager.cpp:1: changing state from(InGame) to(InGameSavingMap)" >> "$log"
[[ "$1" == "--mp-connect" ]] && echo "ClientMultiplayerManager.cpp:1: changing state from(Connecting) to(InGame)" >> "$log"
sig() { echo "couch-$1 $RANDOM" > "$d/saves/_autosave-couch-$1.zip"; printf 'player_index=%s\n' "$2" > "$out/couch-$1-ready.txt"; }
while sleep 0.1; do
    [[ -f "$d/cmd" ]] || continue
    read -r c a < "$d/cmd"; rm -f "$d/cmd"
    case "$c" in
        load)  echo "1 Loading map $d/saves/$a: 5 bytes." >> "$log"; echo x > "$out/couch-solo-ready.txt" ;;
        new)   echo fresh > "$d/saves/_autosave-couch-start.zip"; echo x > "$out/couch-solo-ready.txt" ;;
        mphost) hosting "$d/saves/$a" ;;
        menu)  echo "ServerMultiplayerManager.cpp:1: changing state from(InGame) to(DisconnectingScheduled)" >> "$log" ;;
        failjoin) echo "ClientMultiplayerManager.cpp:1: changing state from(Connecting) to(InitializationFailed)" >> "$log" ;;
        close) exit 0 ;;
        *)     sig "$c" "$a" ;;
    esac
done
GAME
chmod +x "$FACTORIO_BIN"

begin() { # start-mode
    rm -rf "$COUCH_HOME" "$STARTS"; mkdir -p "$S" "$P"/p{1,2}/data/saves "$COUCH_HOME/saves"
    for w in alpha beta; do for i in 1 2; do echo $w > "$P/p$i/data/saves/$w.zip"; done; done
    echo "$1" > "$S/start-mode"
    [[ -n "${2:-}" ]] && eval "$2"
    bash "$REPO/partydeck/wrapper.sh" 0 2 960 1080 .Blinky "" > "$T/w1" 2>&1 & W1=$!
    bash "$REPO/partydeck/wrapper.sh" 1 2 960 1080 .Clyde "" > "$T/w2" 2>&1 & W2=$!
}
tell()  { printf '%s\n' "$2 ${3:-}" > "$P/p$1/data/cmd.tmp"; mv "$P/p$1/data/cmd.tmp" "$P/p$1/data/cmd"; }
last()  { grep "^p$1 " "$STARTS" 2>/dev/null | tail -n 1; }
until_() { local i; for (( i=0; i<150; i++ )); do eval "$1" && return 0; sleep 0.1; done; echo "  (timed out: $1)"; cat "$T/w1" "$T/w2"; return 1; }
gone()  { ! kill -0 "$1" 2>/dev/null; }
finish() { kill "$W1" "$W2" 2>/dev/null; wait "$W1" "$W2" 2>/dev/null; }
menus() { until_ '[[ "$(last 1)$(last 2)" == *p1\ --enable-lua-udp*p2\ --enable-lua-udp* ]]'; sleep 0.5; }
together() { until_ "[[ \"\$(last $1)\" == 'p$1 --host $2' && \"\$(last $((3-$1)))\" == p$((3-$1))\ --mp-connect* && -s \"$S/host-port\" ]]"; }

echo "== left player loads a world, then Save & Quit"
begin menu; menus && ok "both start on the main menu"
tell 1 load alpha.zip; together 1 alpha.zip && ok "left hosts it, right joins"
sleep 0.6; tell 1 quit 2; until_ 'gone $W1 && gone $W2' && ok "Save & Quit closes both"
[[ -f "$COUCH_HOME/saves/alpha (split screen).zip" ]] && ok "quit save is named after the world" || bad "quit save name"
[[ -d "$S/host-claim" ]] && bad "claim left behind" || ok "nothing left behind"

echo "== right player loads a world, then leaves; left takes over"
begin menu; menus; tell 2 load beta.zip; together 2 beta.zip && ok "right hosts it, left joins"
sleep 0.6; tell 2 handover 2; until_ '[[ "$(last 1)" == "p1 --host _autosave-couch-handover.zip" ]]' && ok "left takes over the world"
until_ 'gone $W2' && ok "right is closed"; gone "$W1" && bad "left was closed too" || ok "left plays on"
until_ '[[ -s "$S/host-port" ]]'; is "host is now the left player" 1 "$(cat "$S/host-player")"
is "still the same world" beta "$(cat "$S/world-name")"
tell 1 quit 1; until_ 'gone $W1'; [[ -f "$COUCH_HOME/saves/beta (split screen).zip" ]] && ok "quit save still named beta" || bad "quit save after handover"

echo "== guest leaves; host is not interrupted"
begin menu; menus; tell 1 load alpha.zip; together 1 alpha.zip; n="$(grep -c '^p1' "$STARTS")"
sleep 0.6; tell 1 handover 2; until_ 'gone $W2' && ok "guest is closed"; sleep 1
is "host was not restarted" "$n" "$(grep -c '^p1' "$STARTS")"; gone "$W1" && bad "host closed" || ok "host plays on"; finish

echo "== both pick at the same moment"
begin menu; menus; tell 1 load alpha.zip; tell 2 load beta.zip; until_ '[[ -s "$S/host-port" ]]'
h="$(cat "$S/host-player")"; [[ $h == 1 ]] && w=alpha.zip || w=beta.zip
together "$h" "$w" && ok "one wins (player $h), the other joins it"; finish

echo "== new world from the menu"
begin menu; menus; tell 2 new; until_ '[[ "$(last 2)" == p2\ --host\ world-*.zip ]]' && ok "new world is saved under its own name and hosted"; finish

echo "== picking the start save itself does not delete it"
begin menu; menus; echo keep > "$P/p1/data/saves/_autosave-couch-start.zip"; tell 1 load _autosave-couch-start.zip
together 1 _autosave-couch-start.zip; is "file is still there" keep "$(cat "$P/p1/data/saves/_autosave-couch-start.zip" 2>/dev/null)"; finish

echo "== Multiplayer > Host from the menu"
begin menu; menus; tell 1 mphost beta.zip; until_ '[[ "$(last 2)" == p2\ --mp-connect* ]]' && ok "other joins"
is "host was not restarted" "p1 --enable-lua-udp 34301" "$(last 1)"

echo "== host goes back to the menu, the other picks the next world"
sleep 0.6; tell 1 menu; until_ '[[ ! -d "$S/host-claim" ]]' && ok "world is released"; sleep 1
tell 2 load alpha.zip; together 2 alpha.zip && ok "right hosts the next world, left joins"

echo "== host closes the game from its own menu"
sleep 0.6; tell 2 close; until_ 'gone $W2'; until_ '[[ ! -d "$S/host-claim" ]]' && ok "world is released"
sleep 1; gone "$W1" && bad "other player was closed" || ok "other player is still there"; finish

echo "== join fails once"
begin menu; menus; tell 1 load alpha.zip; together 1 alpha.zip; sleep 0.6; n="$(grep -c 'p2 --mp-connect' "$STARTS")"
tell 2 failjoin; until_ "(( \$(grep -c 'p2 --mp-connect' '$STARTS') > $n ))" && ok "tries again"; finish

echo "== controller comes back: same world, same host, no menu"
begin menu; menus; tell 2 load beta.zip; together 2 beta.zip; sleep 0.6; tell 2 rejoin 1; until_ 'gone $W1 && gone $W2' && ok "both close"
read -r h t < "$S/rejoin-requested"; is "host seat is remembered" 2 "$h"
cp -r "$COUCH_HOME" "$T/keep"
begin "rejoin $h $t" 'rm -rf "$COUCH_HOME"; mv "$T/keep" "$COUCH_HOME"; echo "rejoin $h $t" > "$S/start-mode"; rm -rf "$S/host-claim" "$S"/{host-port,host-player,rejoin-requested} "$P"/p*/data/script-output/*'
together 2 _autosave-couch-rejoin.zip && ok "right hosts again, left joins"
is "still the same world" beta "$(cat "$S/world-name")"; finish

echo "== new world shortcut"
begin new 'mkdir -p "$COUCH_HOME/mods"'; until_ '[[ -d "$S/host-claim" ]]' && ok "left player makes the world"
until_ '[[ "$(last 1)" == p1\ --host\ world-* && "$(last 2)" == p2\ --mp-connect* ]]' && ok "right joins it without a menu"; finish

wait 2>/dev/null; rm -rf "$T"
(( FAIL == 0 )) && echo "=== wrapper tests PASSED ===" || { echo "=== wrapper tests FAILED ==="; exit 1; }

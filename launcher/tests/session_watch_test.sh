#!/usr/bin/env bash
# Tests launcher/session-watch.sh with fake processes (Linux: needs pgrep, python3).
#  1. Controller plugged in mid-game -> "couch-rejoin" is sent to the host's UDP port,
#     and once the players have closed, the PartyDeck session is ended.
#  2. Everyone quit -> the session is ended.
#  4. A third controller never interrupts two players.
#  5. On the main menu there is nothing to save: the session is simply reopened.
#  3. An idle controller that was already plugged in at start does not trigger anything.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"
export COUCH_HOME="$T/home" COUCH_FAKE_PADS_FILE="$T/pads" COUCH_UDP_PORT=34399
mkdir -p "$COUCH_HOME/state"
FAIL=0
ok()  { echo "  [OK] $*"; }
bad() { echo "  [FAIL] $*"; FAIL=1; }

fake_game() { bash -c 'exec -a "factorio --config /x/factorio-splitscreen/players/p1/config.ini" sleep 300' >/dev/null 2>&1 & echo $!; }
fake_kwin() { sleep 300 >/dev/null 2>&1 & echo $!; }
alive() { kill -0 "$1" 2>/dev/null; }
udp_listen() {
    python3 - "$(( COUCH_UDP_PORT + 2 ))" "$T/udp" >/dev/null 2>&1 <<'PY' &
import socket, sys
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", int(sys.argv[1])))
s.settimeout(30)
try:
    data, _ = s.recvfrom(100)
    open(sys.argv[2], "w").write(data.decode())
except socket.timeout:
    pass
PY
    echo $!
}

echo "== 1: second controller added mid-game (player 2 hosts)"
mkdir "$COUCH_HOME/state/host-claim"; echo 2 > "$COUCH_HOME/state/host-player"
echo 1 > "$T/pads"; rm -f "$T/udp"
L="$(udp_listen)"; K="$(fake_kwin)"; G="$(fake_game)"
"$HERE/session-watch.sh" "$K" & W=$!
sleep 4; echo 2 > "$T/pads"; sleep 7
[[ "$(cat "$T/udp" 2>/dev/null)" == "couch-rejoin" ]] && ok "rejoin sent" || bad "no rejoin message"
touch "$COUCH_HOME/state/rejoin-requested"; kill "$G"; sleep 6
alive "$K" && bad "session still open after rejoin" || ok "session closed for rejoin"
kill "$W" "$K" "$L" 2>/dev/null; rm -f "$COUCH_HOME/state/rejoin-requested"

echo "== 2: everyone quit"
K="$(fake_kwin)"; G="$(fake_game)"
"$HERE/session-watch.sh" "$K" & W=$!
sleep 4; kill "$G"; sleep 6
alive "$K" && ok "waits during a possible host handover" || bad "closed too early"
sleep 12
alive "$K" && bad "session still open after quit" || ok "session closed after quit"
kill "$W" "$K" 2>/dev/null

echo "== 3: idle extra controller from the start"
echo 3 > "$T/pads"; rm -f "$T/udp"
L="$(udp_listen)"; K="$(fake_kwin)"; G="$(fake_game)"
"$HERE/session-watch.sh" "$K" & W=$!
sleep 10
[[ -f "$T/udp" ]] && bad "rejoin sent without a new controller" || ok "no rejoin"
kill "$W" "$K" "$G" "$L" 2>/dev/null

echo "== 4: third controller mid-game is ignored"
echo 2 > "$T/pads"; rm -f "$T/udp"
L="$(udp_listen)"; K="$(fake_kwin)"; G="$(fake_game)"
"$HERE/session-watch.sh" "$K" & W=$!
sleep 4; echo 3 > "$T/pads"; sleep 7
[[ -f "$T/udp" ]] && bad "third controller interrupted the game" || ok "nothing happens"
kill "$W" "$K" "$G" "$L" 2>/dev/null

echo "== 5: controller comes back while both are on the main menu"
rm -rf "$COUCH_HOME/state/host-claim" "$COUCH_HOME/state/rejoin-requested"; echo 1 > "$T/pads"
K="$(fake_kwin)"; G="$(fake_game)"
"$HERE/session-watch.sh" "$K" & W=$!
sleep 4; echo 2 > "$T/pads"; sleep 7
[[ -f "$COUCH_HOME/state/rejoin-requested" ]] && ! alive "$K" && ok "session reopens" || bad "session not reopened"
kill "$W" "$K" "$G" 2>/dev/null

wait 2>/dev/null
rm -rf "$T"
(( FAIL == 0 )) && echo "=== session-watch tests PASSED ===" || { echo "=== session-watch tests FAILED ==="; exit 1; }

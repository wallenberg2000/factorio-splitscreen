#!/usr/bin/env bash
# Puts the games on the screen (#25): both side by side, or one over the whole screen while
# the other keeps running, unseen and silent, behind it. Nothing is restarted.
# Usage: layout.sh <couch home> both|1|2      (called by seats.py)
set -uo pipefail
STATE="$1/state"
SHOW="$2"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
unset LD_PRELOAD LD_LIBRARY_PATH      # Steam's overlay makes every small command slow

declare -A DISP=() PID=()
for s in 1 2; do
    # Written by the player's wrapper: "<X display> <width> <height>" of its half.
    read -r DISP[$s] W H < "$STATE/seat-p$s" || exit 1
    PID[$s]="$(pgrep -o -f -- "^[^ ]*gamescope[^ ]* .*/wrapper\.sh $(( s - 1 )) 2 " || echo 0)"
done

# The size of the picture inside a player's window; the game follows it at once. A request
# made while the window itself is still changing size is lost, so check and ask again.
resize() {
    local try
    for try in 1 2 3 4 5 6; do
        timeout 5 env DISPLAY="${DISP[$1]}" xprop -root -f GAMESCOPE_XWAYLAND_MODE_CONTROL 32c \
            -set GAMESCOPE_XWAYLAND_MODE_CONTROL "0, $2, $H, 0"
        sleep 0.4
        timeout 5 env DISPLAY="${DISP[$1]}" xwininfo -root | grep -q "^  Width: $2\$" && (( try > 1 )) && return 0
    done
}

# KWin places the windows. This takes over from PartyDeck's own script, which would put the
# hidden window back in its half whenever anything changes.
place() {
    local js="$STATE/layout.js" kwin=(timeout 5 busctl --user call org.kde.KWin /Scripting org.kde.kwin.Scripting)
    cat > "$js" <<JS
const seats = { 1: ${PID[1]}, 2: ${PID[2]} };
const show = "$SHOW";
function arrange() {
  const all = workspace.windowList();
  for (const seat of [1, 2]) {
    for (const w of all) {
      if (w.pid != seats[seat]) continue;
      const s = w.output.geometry;
      const front = show == "both" || show == String(seat);
      const half = { x: s.x + (seat - 1) * s.width / 2, y: s.y, width: s.width / 2, height: s.height };
      w.noBorder = true;
      w.keepAbove = front;
      w.keepBelow = !front;
      w.frameGeometry = show == String(seat) ? { x: s.x, y: s.y, width: s.width, height: s.height } : half;
      if (show == String(seat)) workspace.activeWindow = w;
    }
  }
}
function later() {
  const t = new QTimer();
  t.interval = 100; t.singleShot = true;
  t.timeout.connect(arrange);
  t.start();
}
arrange();
workspace.windowAdded.connect(later);
JS
    "${kwin[@]}" unloadScript s splitscreen
    "${kwin[@]}" unloadScript s couch-layout
    "${kwin[@]}" loadScript ss "$js" couch-layout
    "${kwin[@]}" start
}

# Sound of the hidden game off.
sound() {
    command -v pactl >/dev/null 2>&1 || return 0
    local id
    timeout 5 pactl list sink-inputs 2>/dev/null | awk -v name="Factorio seat $1" '
        /^Sink Input #/ { id = substr($3, 2) }
        index($0, "= \"" name "\"") { print id }' | sort -u | while read -r id; do
        timeout 5 pactl set-sink-input-mute "$id" "$2"
    done
}

{
    if [[ "$SHOW" == both ]]; then
        place
        sound 1 0; sound 2 0
        resize 1 "$W" & resize 2 "$W" &
        wait
    else
        place
        sound $(( 3 - SHOW )) 1; sound "$SHOW" 0
        resize "$SHOW" $(( W * 2 ))
    fi
} >/dev/null

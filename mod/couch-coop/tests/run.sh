#!/usr/bin/env bash
# Automated tests for mod/couch-coop (#7, #10).
# Stage 1: headless server test (save + signal files + player_index propagation).
# Stage 2: real-player GUI & handler test (build_gui, starter-item deduplication,
#          teleport_next_to, toggle_camera) via isolated --load-game run.
# Everything runs inside .testenv/mod-tests/ (never touches real Factorio install/saves).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
MOD_SRC="$REPO_ROOT/mod/couch-coop"
TEST_ROOT="$REPO_ROOT/.testenv/mod-tests"

# shellcheck disable=SC1091
COUCH_SYNC_VANILLA_SAVES=0 source "$REPO_ROOT/launcher/common.sh"
FACTORIO_BIN="$(find_factorio_bin)"

rm -rf "$TEST_ROOT"
mkdir -p "$TEST_ROOT/data/mods" "$TEST_ROOT/data/saves"

# Install couch-coop mod under test
cp -r "$MOD_SRC" "$TEST_ROOT/data/mods/couch-coop"

# Create test-runner mod covering both headless (no players) and real-player (GUI) stages
TEST_MOD="$TEST_ROOT/data/mods/couch-coop-test_0.1.0"
mkdir -p "$TEST_MOD"
cat > "$TEST_MOD/info.json" <<'EOF'
{
  "name": "couch-coop-test",
  "version": "0.1.0",
  "title": "Couch Co-op Test Runner",
  "author": "test",
  "factorio_version": "2.1",
  "dependencies": ["base >= 2.1.0", "couch-coop >= 0.1.0"]
}
EOF

cat > "$TEST_MOD/control.lua" <<'EOF'
local step = 0
local gui_tested = false

script.on_event(defines.events.on_tick, function(event)
  -- Real-player GUI & gameplay checks when a player exists (Stage 2)
  local p1 = game.get_player(1)
  if p1 and p1.valid and not gui_tested and event.tick >= 15 then
    gui_tested = true
    assert(remote.interfaces["couch_coop"], "couch_coop remote interface missing")

    -- Verify GUI bar built cleanly (catches invalid style names like quick_bar_window_frame)
    assert(remote.call("couch_coop", "build_gui", 1) == true, "build_gui failed")
    local bar = p1.gui.top["couch_coop_bar"]
    assert(bar and bar.valid, "couch_coop_bar missing from player.gui.top")
    local flow = bar["couch_coop_flow"]
    assert(flow and flow["couch_coop_jump"] and flow["couch_coop_handover"] and flow["couch_coop_quit"],
      "expected buttons missing from couch_coop_flow")

    -- Verify starter items are not duplicated on top of Freeplay's created_items
    local iron_before = p1.get_item_count("iron-plate")
    remote.call("couch_coop", "give_starter_items", 1)
    assert(p1.get_item_count("iron-plate") == iron_before, "starter items duplicated")

    -- Verify teleport_next_to works cleanly with a real player
    assert(remote.call("couch_coop", "teleport_next_to", 1, 1) == true, "teleport_next_to failed")

    -- Verify toggle_camera handles no-teammate case without error
    assert(remote.call("couch_coop", "toggle_camera", 1) == false, "toggle_camera should return false with 1 player")

    -- Verify vanilla minimap is hidden and custom borderless minimap is placed (#19)
    assert(remote.call("couch_coop", "update_minimap", 1) == true, "update_minimap failed")
    assert(p1.game_view_settings.show_minimap == false, "vanilla show_minimap should be false")
    local mm = p1.gui.screen["couch_coop_minimap"]
    assert(mm and mm.valid and mm.type == "minimap", "couch_coop_minimap missing or wrong type")
    assert(mm.location.y == 0, "minimap should sit at top edge (y=0)")
    local edge = remote.call("couch_coop", "minimap_edge", 1)
    assert(edge == "top-right", "a player alone gets the minimap top-right, not " .. tostring(edge))
    if p1.character and p1.character.valid then
      assert(mm.entity == p1.character, "minimap should follow player character")
    end

    -- Verify the black divider sprite prototype loads and can be added cleanly
    assert(helpers.is_valid_sprite_path("couch-coop-black"), "couch-coop-black sprite missing")
    local div = p1.gui.screen.add{
      type = "sprite",
      name = "couch_coop_test_div",
      sprite = "couch-coop-black",
      resize_to_sprite = false
    }
    div.ignored_by_interaction = true
    assert(div and div.valid, "divider sprite failed to create")
    div.destroy()

    -- Save & Quit: the built-in minimap must be on in that save, because it is also opened
    -- in normal Factorio without this mod (#23). A second press does nothing for 5 s.
    storage.quit_tick = event.tick
    p1.game_view_settings.show_minimap = false
    assert(remote.call("couch_coop", "trigger_quit", 1) == true, "trigger_quit refused")
    assert(p1.game_view_settings.show_minimap == true, "built-in minimap still hidden in the quit save")
    assert(remote.call("couch_coop", "trigger_quit", 1) == false, "second press saved again")
    assert(remote.call("couch_coop", "trigger_handover", 1) == false, "Leave right after Quit saved again")

    helpers.write_file("couch-gui-test-pass.txt", "GUI_PASS\n", false)
    log("COUCH_TEST: GUI_PASS")
  end

  -- Headless handover & quit signal checks (Stage 1)
  if not game.is_multiplayer() then return end
  if step == 0 and event.tick >= 10 then
    step = 1
    assert(remote.interfaces["couch_coop"], "couch_coop remote interface missing")
    assert(remote.call("couch_coop", "trigger_handover", 2) == true, "trigger_handover failed")
    log("COUCH_TEST: handover triggered at tick " .. event.tick)
  elseif step == 1 and event.tick >= 20 and remote.call("couch_coop", "trigger_quit", 1) then
    step = 2
    assert(event.tick >= 310, "quit was not held back after handover: tick " .. event.tick)
    log("COUCH_TEST: quit triggered at tick " .. event.tick)
  elseif step == 2 and event.tick >= 330 then
    step = 3
    helpers.write_file("couch-test-pass.txt", "PASS\n", false)
    log("COUCH_TEST: ALL_PASS")
  end
end)
EOF

WRITE_DATA="$TEST_ROOT/data"
if command -v cygpath >/dev/null 2>&1; then
    WRITE_DATA="$(cygpath -m "$WRITE_DATA")"
fi

cat > "$TEST_ROOT/config.ini" <<EOF
[path]
read-data=__PATH__executable__/../../data
write-data=$WRITE_DATA

[graphics]
full-screen=false
EOF

SAVE_PATH="$TEST_ROOT/data/saves/test-world.zip"
if command -v cygpath >/dev/null 2>&1; then
    CFG_ARG="$(cygpath -m "$TEST_ROOT/config.ini")"
    SAVE_ARG="$(cygpath -m "$SAVE_PATH")"
    SRV_ARG="$(cygpath -m "$REPO_ROOT/launcher/server-settings.json")"
else
    CFG_ARG="$TEST_ROOT/config.ini"
    SAVE_ARG="$SAVE_PATH"
    SRV_ARG="$REPO_ROOT/launcher/server-settings.json"
fi

echo "[test] Creating test map..."
"$FACTORIO_BIN" --config "$CFG_ARG" --create "$SAVE_ARG" >/dev/null

echo "[test] Stage 1: headless server (handover + quit saves & player_index signal)..."
"$FACTORIO_BIN" \
    --config "$CFG_ARG" \
    --start-server "$SAVE_ARG" \
    --server-settings "$SRV_ARG" > "$TEST_ROOT/server.log" 2>&1 &
SRV_PID=$!

trap 'kill "$SRV_PID" 2>/dev/null || true' EXIT

PASS_FILE="$TEST_ROOT/data/script-output/couch-test-pass.txt"
HANDOVER_SIG="$TEST_ROOT/data/script-output/couch-handover-ready.txt"
QUIT_SIG="$TEST_ROOT/data/script-output/couch-quit-ready.txt"
HANDOVER_ZIP="$TEST_ROOT/data/saves/_autosave-couch-handover.zip"
QUIT_ZIP="$TEST_ROOT/data/saves/_autosave-couch-quit.zip"

deadline=30
while (( deadline > 0 )); do
    [[ -f "$PASS_FILE" ]] && break
    if ! kill -0 "$SRV_PID" 2>/dev/null; then
        echo "FAIL: Factorio server exited early!" >&2
        tail -n 40 "$TEST_ROOT/server.log" >&2
        exit 1
    fi
    sleep 0.5
    deadline=$(( deadline - 1 ))
done

kill "$SRV_PID" 2>/dev/null || true
wait "$SRV_PID" 2>/dev/null || true

fail=0
for f in "$PASS_FILE" "$HANDOVER_SIG" "$QUIT_SIG" "$HANDOVER_ZIP" "$QUIT_ZIP"; do
    if [[ -f "$f" ]]; then
        echo "  [OK] $(basename "$f")"
    else
        echo "  [FAIL] Missing: $f" >&2
        fail=1
    fi
done

if grep -q "player_index=2" "$HANDOVER_SIG" 2>/dev/null; then
    echo "  [OK] couch-handover-ready.txt records player_index=2"
else
    echo "  [FAIL] player_index=2 missing from couch-handover-ready.txt" >&2
    fail=1
fi

if grep -q "Error MainLoop.cpp" "$TEST_ROOT/server.log"; then
    echo "  [FAIL] Lua error detected in server.log!" >&2
    grep -A 10 "Error MainLoop.cpp" "$TEST_ROOT/server.log" >&2
    fail=1
fi

# Stage 2: real-player GUI & handler test (runs whenever a display is available, or on Windows)
GUI_PASS_FILE="$TEST_ROOT/data/script-output/couch-gui-test-pass.txt"
if [[ "${SKIP_GUI_TEST:-0}" != "1" ]] && [[ -n "${DISPLAY:-}" || -n "${WAYLAND_DISPLAY:-}" || "${OSTYPE:-}" == msys* || "${OSTYPE:-}" == cygwin* ]]; then
    echo "[test] Stage 2: real-player GUI & handler test (--load-game)..."
    SteamAppId=427520 "$FACTORIO_BIN" \
        --config "$CFG_ARG" \
        --load-game "$SAVE_ARG" \
        --window-size 640x400 \
        --disable-audio > "$TEST_ROOT/gui.log" 2>&1 &
    GUI_PID=$!

    deadline=40
    while (( deadline > 0 )); do
        [[ -f "$GUI_PASS_FILE" ]] && break
        if ! kill -0 "$GUI_PID" 2>/dev/null; then
            break
        fi
        sleep 0.5
        deadline=$(( deadline - 1 ))
    done

    kill "$GUI_PID" 2>/dev/null || true
    wait "$GUI_PID" 2>/dev/null || true

    if [[ -f "$TEST_ROOT/data/script-output/couch-solo-ready.txt" ]]; then
        echo "  [OK] a world opened in single player is announced to the launcher (#28)"
    else
        echo "  [FAIL] couch-solo-ready.txt missing" >&2
        fail=1
    fi
    if [[ -f "$GUI_PASS_FILE" ]]; then
        echo "  [OK] couch-gui-test-pass.txt (GUI bar, starter-item dedup, teleport, camera)"
    else
        echo "  [FAIL] Stage 2 GUI test did not pass!" >&2
        tail -n 30 "$TEST_ROOT/data/factorio-current.log" 2>/dev/null >&2 || true
        fail=1
    fi
else
    echo "[test] Stage 2 skipped (no display available)."
fi

if (( fail != 0 )); then
    echo "=== mod/couch-coop tests FAILED ===" >&2
    exit 1
fi

echo "=== mod/couch-coop tests PASSED ==="

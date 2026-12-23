-- Couch Co-op companion mod (Factorio 2.1, base game)
-- Features (#7, #10, #19):
--   1. Spawn a new player next to the one already in the world.
--   2. Shared start: top up missing starter items without duplicating Freeplay's created_items.
--   3. Compact controller-friendly HUD bar: Jump to teammate, optional small camera
--      (following target.character via cam.entity), Leave (the launcher gives the other player the whole screen; host handover as fallback),
--      and Save & Quit.
--   4. Tell the launcher when a world was opened from the main menu (#28), and race-free handover / quit save signaling via blocking game.auto_save() +
--      next-tick helpers.write_file() carrying the leaving player_index.
--   5. Hide the vanilla minimap and place a borderless minimap on each player's inner top
--      edge so two side-by-side windows meet in the top centre of the TV (#19).

local STARTER_ITEMS = {
  { name = "iron-plate", count = 8 },
  { name = "burner-mining-drill", count = 1 },
  { name = "stone-furnace", count = 1 },
  { name = "wood", count = 1 }
}

local GUI_ROOT_NAME = "couch_coop_bar"
local CAM_FRAME_NAME = "couch_coop_cam_frame"
local MINIMAP_NAME = "couch_coop_minimap"
local DIVIDER_LEFT_NAME = "couch_coop_divider_left"
local DIVIDER_RIGHT_NAME = "couch_coop_divider_right"
local MINIMAP_MIN_PX = 160
local MINIMAP_HEIGHT_FRACTION = 0.20
local MINIMAP_ZOOM = 1.0
local DIVIDER_EDGE_PX = 2

local function ensure_storage()
  storage.given_starter = storage.given_starter or {}
  storage.pending_starter = storage.pending_starter or {}
end

local function find_host_or_anchor(exclude_index)
  local p1 = game.get_player(1)
  if p1 and p1.valid and p1.index ~= exclude_index and p1.character then
    return p1
  end
  for _, p in pairs(game.connected_players) do
    if p.valid and p.index ~= exclude_index and p.character then
      return p
    end
  end
  return nil
end

local function find_next_teammate(player, current_target_idx)
  local candidates = {}
  for _, p in pairs(game.connected_players) do
    if p.valid and p.index ~= player.index and p.character then
      candidates[#candidates + 1] = p
    end
  end
  if #candidates == 0 then
    return nil
  end
  table.sort(candidates, function(a, b) return a.index < b.index end)
  if current_target_idx then
    for _, p in ipairs(candidates) do
      if p.index > current_target_idx then
        return p
      end
    end
  end
  return candidates[1]
end

local function teleport_next_to(player, target)
  if not (player and player.valid and target and target.valid) then
    return false
  end
  if player.controller_type == defines.controllers.cutscene then
    player.exit_cutscene()
  end
  local surface = target.surface
  local pos = surface.find_non_colliding_position("character", target.position, 12, 0.5)
  if not pos then
    pos = { x = target.position.x + 2, y = target.position.y }
  end
  return player.teleport(pos, surface)
end

local function give_starter_items(player)
  ensure_storage()
  if storage.given_starter[player.index] then
    return
  end
  if not settings.global["couch-coop-shared-start"].value then
    storage.given_starter[player.index] = true
    return
  end
  -- Top up only missing items so Freeplay's own created_items are never duplicated.
  for _, item in ipairs(STARTER_ITEMS) do
    if prototypes.item[item.name] then
      local have = player.get_item_count(item.name)
      if have < item.count then
        player.insert{ name = item.name, count = item.count - have }
      end
    end
  end
  storage.given_starter[player.index] = true
end

local function build_gui(player)
  if not (player and player.valid) then return end
  local top = player.gui.top
  if top[GUI_ROOT_NAME] then
    top[GUI_ROOT_NAME].destroy()
  end

  local frame = top.add{
    type = "frame",
    name = GUI_ROOT_NAME,
    direction = "horizontal"
  }
  local flow = frame.add{
    type = "flow",
    name = "couch_coop_flow",
    direction = "horizontal"
  }

  flow.add{
    type = "button",
    name = "couch_coop_jump",
    caption = { "couch-coop.btn-jump" },
    tooltip = { "couch-coop.btn-jump-tooltip" }
  }

  local cam_enabled = settings.get_player_settings(player)["couch-coop-enable-camera"].value
  if cam_enabled then
    flow.add{
      type = "button",
      name = "couch_coop_cam",
      caption = { "couch-coop.btn-cam" },
      tooltip = { "couch-coop.btn-cam-tooltip" }
    }
  end

  flow.add{
    type = "button",
    name = "couch_coop_handover",
    caption = { "couch-coop.btn-handover" },
    tooltip = { "couch-coop.btn-handover-tooltip" }
  }

  flow.add{
    type = "button",
    name = "couch_coop_quit",
    caption = { "couch-coop.btn-quit" },
    tooltip = { "couch-coop.btn-quit-tooltip" }
  }
end

-- Seat of a player: 2 for the launcher's fixed name "Player2" (right side), otherwise 1
-- (left; the user's own name or "Player1"). Not player.index: whoever starts a world gets
-- index 1, and that can be the right player.
local function player_slot(player)
  return player.name == "Player2" and 2 or 1
end

-- Seats whose player is away (pressed Leave, or their controller is off): 0 = nobody, 1, 2.
-- Their game keeps running unseen, so they stay connected; the launcher's seats.py tells us.
local function is_away(player)
  return (storage.away or 0) == player_slot(player)
end

-- This player's tile position (1 = left, 2 = right) and the number of connected players.
local function player_tile_position(player)
  local pos, count = 1, 0
  for _, p in pairs(game.connected_players) do
    if p.valid and (p.index == player.index or not is_away(p)) then
      count = count + 1
      if p.index ~= player.index then
        local mine, theirs = player_slot(player), player_slot(p)
        if theirs < mine or (theirs == mine and p.index < player.index) then
          pos = pos + 1
        end
      end
    end
  end
  return pos, math.max(count, 1)
end

-- Which edge the single shared minimap sits on: two players share one on the right player's
-- "top-left" (touching the centre of the TV); alone it is at "top-right". nil = no minimap.
local function minimap_edge_for_player(player)
  local pos, count = player_tile_position(player)
  if count >= 2 then
    return (pos == 2) and "top-left" or nil
  end
  return "top-right"
end

local function set_divider_edge(screen, name, show, x_px, logical_w, logical_h)
  local existing = screen[name]
  if not show then
    if existing and existing.valid then
      existing.destroy()
    end
    return
  end
  local div = existing
  if not (div and div.valid) then
    div = screen.add{
      type = "sprite",
      name = name,
      sprite = "couch-coop-black",
      resize_to_sprite = false
    }
    div.ignored_by_interaction = true
  end
  div.style.width = logical_w
  div.style.height = logical_h
  div.style.minimal_width = logical_w
  div.style.maximal_width = logical_w
  div.style.minimal_height = logical_h
  div.style.maximal_height = logical_h
  div.location = { x = x_px, y = 0 }
end

local function update_minimap(player)
  if not (player and player.valid) then return end

  -- Always hide Factorio's built-in minimap (hard-coded per #19).
  player.game_view_settings.show_minimap = false

  local res = player.display_resolution
  local scale = player.display_scale
  if not scale or scale <= 0 then scale = 1.0 end
  local win_w = (res and res.width and res.width > 0) and res.width or 960
  local win_h = (res and res.height and res.height > 0) and res.height or 1080

  local screen = player.gui.screen
  local pos, count = player_tile_position(player)

  -- Thin vertical black divider line (top to bottom) along every shared inner seam.
  local show_left_div = (count >= 2 and pos == 2)
  local show_right_div = (count >= 2 and pos == 1)
  local logical_div_w = math.max(1, math.ceil(DIVIDER_EDGE_PX / scale))
  local logical_div_h = math.max(1, math.ceil(win_h / scale))
  local phys_div_w = math.floor(logical_div_w * scale + 0.5)

  set_divider_edge(screen, DIVIDER_LEFT_NAME, show_left_div, 0, logical_div_w, logical_div_h)
  set_divider_edge(screen, DIVIDER_RIGHT_NAME, show_right_div, math.max(0, win_w - phys_div_w), logical_div_w, logical_div_h)

  local edge = minimap_edge_for_player(player)
  local bar = player.gui.top[GUI_ROOT_NAME]

  if not edge then
    local existing = screen[MINIMAP_NAME]
    if existing and existing.valid then
      existing.destroy()
    end
    player.game_view_settings.show_research_info = true
    if bar and bar.valid then
      bar.style.left_margin = 0
    end
    return
  end

  local minimap = screen[MINIMAP_NAME]
  if not (minimap and minimap.valid) then
    minimap = screen.add{
      type = "minimap",
      name = MINIMAP_NAME,
      position = player.position,
      surface_index = player.surface.index,
      zoom = MINIMAP_ZOOM
    }
  end

  -- Follow character directly when present; otherwise track player.position (map/editor).
  if player.character and player.character.valid then
    minimap.entity = player.character
  else
    minimap.entity = nil
    minimap.position = player.position
    minimap.surface_index = player.surface.index
  end

  -- Size ~20% of window height (min 160 physical px), converted to logical px for style.
  local phys_size = math.max(MINIMAP_MIN_PX, math.floor(win_h * MINIMAP_HEIGHT_FRACTION))
  if phys_size > win_w then
    phys_size = win_w
  end
  local logical_size = math.max(1, math.floor((phys_size / scale) + 0.5))

  minimap.style.width = logical_size
  minimap.style.height = logical_size
  minimap.style.minimal_width = logical_size
  minimap.style.maximal_width = logical_size
  minimap.style.minimal_height = logical_size
  minimap.style.maximal_height = logical_size

  local x = 0
  if edge == "top-right" then
    x = math.max(0, win_w - phys_size)
  else
    -- Place flush to the right of the left-edge black divider line
    x = show_left_div and phys_div_w or 0
  end
  minimap.location = { x = x, y = 0 }

  -- Research box is unobstructed (the left player has no minimap).
  player.game_view_settings.show_research_info = true

  -- Keep the top-left Co-op bar clear of a top-left minimap on the right player's window.
  if bar and bar.valid then
    bar.style.left_margin = (edge == "top-left") and (logical_size + logical_div_w + 4) or 0
  end
end

local function update_all_minimaps()
  for _, player in pairs(game.connected_players) do
    if player and player.valid then
      update_minimap(player)
    end
  end
end

local function toggle_camera(player)
  ensure_storage()
  local left = player.gui.left
  if left[CAM_FRAME_NAME] then
    left[CAM_FRAME_NAME].destroy()
    return false
  end

  local target = find_next_teammate(player, nil)
  if not (target and target.character) then
    player.print({ "couch-coop.msg-no-target" })
    return false
  end

  local frame = left.add{
    type = "frame",
    name = CAM_FRAME_NAME,
    caption = target.name,
    direction = "vertical"
  }
  local cam = frame.add{
    type = "camera",
    name = "couch_coop_cam_widget",
    position = target.position,
    surface_index = target.surface.index,
    zoom = 0.5
  }
  cam.entity = target.character
  cam.style.width = 160
  cam.style.height = 120
  return true
end

-- Signal waiting to be written next tick (see trigger_save_and_signal). Every peer runs the
-- same events, so they all set it; it only drives helpers.write_file, never game state.
local pending_signal = nil

-- After Leave or Save & Quit the launcher needs a second or two to react. Ignore more
-- presses meanwhile, or the world is saved twice. Kept in storage as a tick, because it
-- decides whether the game saves and must be the same for every player; it runs out by itself.
local SAVE_COOLDOWN_TICKS = 5 * 60

local function trigger_save_and_signal(save_suffix, signal_file, message_key, player_index)
  ensure_storage()
  if storage.save_cooldown_until and game.tick < storage.save_cooldown_until then
    return false
  end
  storage.save_cooldown_until = game.tick + SAVE_COOLDOWN_TICKS
  if save_suffix == "couch-quit" then
    -- This save also goes to normal Factorio, where the mod is not there to draw its own
    -- minimap. Hiding the built-in one is stored in the save, so show it again first.
    for _, p in pairs(game.players) do
      p.game_view_settings.show_minimap = true
    end
  end
  game.print({ message_key })
  game.auto_save(save_suffix)
  -- The launcher counts seats, not Factorio's player index.
  local leaver = player_index and game.get_player(player_index)
  -- The save is written at the end of this tick; the signal file follows next tick so
  -- the launcher only sees it once the .zip is done. Kept in a plain Lua variable, NOT in
  -- storage: storage goes into that very save, and loading it would fire the signal
  -- again (the rejoin save reopened the join screen forever).
  pending_signal = {
    file = signal_file,
    tick = game.tick + 1,
    save = "_autosave-" .. save_suffix .. ".zip",
    player_index = leaver and player_slot(leaver) or player_index or 1
  }
  return true
end

-- Both players start on Factorio's main menu. "Load game" and "New game" there open a
-- single-player world the other player cannot join, so tell the launcher, which reopens the
-- same world for both (#28). A loaded world is read again from its own file; a new one has
-- no file yet, so save it first. Never runs in multiplayer.
local solo_checked = false
local function announce_solo_world(tick)
  solo_checked = true
  if game.is_multiplayer() then return end
  game.print({ "couch-coop.msg-opening-for-both" })
  if tick <= 1 then
    game.auto_save("couch-start")
  end
  pending_signal = { file = "couch-solo-ready.txt", tick = tick + 1, save = "_autosave-couch-start.zip", player_index = 1 }
end

local function handle_jump(player)
  local target = find_next_teammate(player, nil)
  if not target then
    player.print({ "couch-coop.msg-no-target" })
    return false
  end
  local ok = teleport_next_to(player, target)
  if ok then
    player.print({ "couch-coop.msg-jumped", target.name })
  end
  return ok
end

script.on_init(function()
  ensure_storage()
  for _, player in pairs(game.players) do
    build_gui(player)
    update_minimap(player)
  end
end)

script.on_configuration_changed(function()
  ensure_storage()
  -- Saves made by mod 0.1.0 carry a stale signal in storage; drop it.
  storage.pending_signal = nil
  for _, player in pairs(game.players) do
    build_gui(player)
    update_minimap(player)
  end
end)

script.on_event(defines.events.on_player_created, function(event)
  ensure_storage()
  local player = game.get_player(event.player_index)
  if not (player and player.valid) then return end

  if player.index > 1 then
    local anchor = find_host_or_anchor(player.index)
    if anchor then
      teleport_next_to(player, anchor)
    end
  end

  -- The scenario script (freeplay) handles on_player_created after all mods and
  -- inserts its own created_items then. Top up one tick later, so we only add what
  -- the scenario did not give, instead of giving everything twice.
  storage.pending_starter[player.index] = game.tick + 1
  build_gui(player)
  update_all_minimaps()
end)

script.on_event(defines.events.on_player_joined_game, function(event)
  local player = game.get_player(event.player_index)
  if player and player.valid then
    build_gui(player)
  end
  update_all_minimaps()
end)

script.on_event(defines.events.on_player_left_game, function(event)
  -- Clean up any teammate camera widgets whose target disconnected
  for _, player in pairs(game.connected_players) do
    local frame = player.gui.left[CAM_FRAME_NAME]
    if frame then
      local cam = frame["couch_coop_cam_widget"]
      if not (cam and cam.valid and cam.entity and cam.entity.valid) then
        frame.destroy()
      end
    end
  end
  update_all_minimaps()
end)

script.on_event(defines.events.on_player_display_resolution_changed, function(event)
  local player = game.get_player(event.player_index)
  if player and player.valid then
    update_minimap(player)
  end
end)

script.on_event(defines.events.on_player_display_scale_changed, function(event)
  local player = game.get_player(event.player_index)
  if player and player.valid then
    update_minimap(player)
  end
end)

script.on_event(defines.events.on_player_controller_changed, function(event)
  local player = game.get_player(event.player_index)
  if player and player.valid then
    update_minimap(player)
  end
end)

script.on_event(defines.events.on_player_changed_surface, function(event)
  local player = game.get_player(event.player_index)
  if player and player.valid then
    update_minimap(player)
  end
end)

script.on_event(defines.events.on_runtime_mod_setting_changed, function(event)
  if event.setting == "couch-coop-enable-camera" and event.player_index then
    local player = game.get_player(event.player_index)
    if player and player.valid then
      build_gui(player)
    end
  end
end)

script.on_event(defines.events.on_gui_click, function(event)
  local name = event.element and event.element.name
  if not name then return end
  local player = game.get_player(event.player_index)
  if not (player and player.valid) then return end

  if name == "couch_coop_jump" then
    handle_jump(player)
  elseif name == "couch_coop_cam" then
    toggle_camera(player)
  elseif name == "couch_coop_handover" then
    trigger_save_and_signal("couch-handover", "couch-handover-ready.txt", "couch-coop.msg-handover-saving", player.index)
  elseif name == "couch_coop_quit" then
    trigger_save_and_signal("couch-quit", "couch-quit-ready.txt", "couch-coop.msg-quit-saving", player.index)
  end
end)

-- A new controller was plugged in during a split-screen session: the launcher's
-- watcher sends "couch-rejoin" by UDP to the host (started with --enable-lua-udp).
-- Save, then both games close and split screen opens again in the same world.
script.on_event(defines.events.on_udp_packet_received, function(event)
  local away = tonumber(string.match(event.payload, "^couch%-away ([012])$"))
  if away then
    ensure_storage()
    if (storage.away or 0) ~= away then
      storage.away = away
      game.print({ away == 0 and "couch-coop.msg-player-back" or "couch-coop.msg-player-away" })
      update_all_minimaps()
    end
    return
  end
  if event.payload == "couch-quit" then
    trigger_save_and_signal("couch-quit", "couch-quit-ready.txt", "couch-coop.msg-quit-saving", 1)
    return
  end
  if event.payload == "couch-rejoin" then
    ensure_storage()
    if not pending_signal then
      trigger_save_and_signal("couch-rejoin", "couch-rejoin-ready.txt", "couch-coop.msg-rejoin-saving", 1)
    end
  end
end)

-- Nothing can hurt the character of a player who is away.
script.on_event(defines.events.on_entity_damaged, function(event)
  local character = event.entity
  local player = character.valid and character.player
  if player and is_away(player) then
    character.health = character.health + event.final_damage_amount
  end
end, { { filter = "type", type = "character" } })

script.on_event(defines.events.on_tick, function(event)
  ensure_storage()
  if not solo_checked then announce_solo_world(event.tick) end
  -- Only the host is started with --enable-lua-udp; elsewhere this does nothing.
  if event.tick % 15 == 0 then
    pcall(helpers.recv_udp)
  end
  -- Keep minimap centred on player.position whenever there is no character (e.g. remote/map view).
  if event.tick % 10 == 0 then
    for _, player in pairs(game.connected_players) do
      if player and player.valid and not (player.character and player.character.valid) then
        local minimap = player.gui.screen[MINIMAP_NAME]
        if minimap and minimap.valid then
          minimap.entity = nil
          minimap.position = player.position
          minimap.surface_index = player.surface.index
        end
      end
    end
  end
  if next(storage.pending_starter) then
    for player_index, due in pairs(storage.pending_starter) do
      if event.tick >= due then
        storage.pending_starter[player_index] = nil
        local player = game.get_player(player_index)
        if player and player.valid then
          give_starter_items(player)
        end
      end
    end
  end
  if pending_signal and event.tick >= pending_signal.tick then
    local sig = pending_signal
    pending_signal = nil
    local body = "save=" .. sig.save
      .. "\ntick=" .. tostring(event.tick)
      .. "\nplayer_index=" .. tostring(sig.player_index) .. "\n"
    helpers.write_file(sig.file, body, false)
  end
end)

-- Console commands (carry caller's player_index so non-host leave never drops the host)
commands.add_command("couch-jump", "Teleport next to another connected player", function(cmd)
  local player = cmd.player_index and game.get_player(cmd.player_index)
  if player then handle_jump(player) end
end)

commands.add_command("couch-handover", "Save world and leave (handover if host, close client if non-host)", function(cmd)
  local idx = cmd.player_index or 1
  trigger_save_and_signal("couch-handover", "couch-handover-ready.txt", "couch-coop.msg-handover-saving", idx)
end)

commands.add_command("couch-quit", "Save world and cleanly close all clients", function(cmd)
  local idx = cmd.player_index or 1
  trigger_save_and_signal("couch-quit", "couch-quit-ready.txt", "couch-coop.msg-quit-saving", idx)
end)

-- Remote interface for automated tests
remote.add_interface("couch_coop", {
  build_gui = function(player_index)
    local p = game.get_player(player_index)
    if not p then return false end
    build_gui(p)
    return p.gui.top[GUI_ROOT_NAME] ~= nil
  end,
  update_minimap = function(player_index)
    local p = game.get_player(player_index)
    if not p then return false end
    update_minimap(p)
    local m = p.gui.screen[MINIMAP_NAME]
    return m ~= nil and m.valid
  end,
  minimap_edge = function(player_index)
    local p = game.get_player(player_index)
    if not p then return nil end
    return minimap_edge_for_player(p)
  end,
  give_starter_items = function(player_index)
    local p = game.get_player(player_index)
    if not p then return false end
    give_starter_items(p)
    return true
  end,
  teleport_next_to = function(player_index, target_index)
    local p = game.get_player(player_index)
    local t = game.get_player(target_index)
    return teleport_next_to(p, t)
  end,
  jump = function(player_index)
    local p = game.get_player(player_index)
    return p and handle_jump(p) or false
  end,
  toggle_camera = function(player_index)
    local p = game.get_player(player_index)
    return p and toggle_camera(p) or false
  end,
  trigger_handover = function(player_index)
    return trigger_save_and_signal("couch-handover", "couch-handover-ready.txt", "couch-coop.msg-handover-saving", player_index or 1)
  end,
  trigger_quit = function(player_index)
    return trigger_save_and_signal("couch-quit", "couch-quit-ready.txt", "couch-coop.msg-quit-saving", player_index or 1)
  end
})

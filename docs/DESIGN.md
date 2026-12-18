# Design

Goal: one to three people play one Factorio world on one Steam Deck, each with their own controller, character,
inventory and part of the screen. It starts from Gaming Mode with one shortcut and needs no keyboard.

**Recommendation (2026-12-18):** one Factorio client per player, tiled by PartyDeck, and **player 1's client hosts
the game** (`--host`). No separate headless server unless testing shows we need it. Two players work in handheld
mode and docked. Three players are a docked-to-TV feature. A companion mod (`couch-coop`) makes the shared start
comfortable. The reasoning follows.

## How other games do split screen

There are three ways games get split screen. They differ in how much of the game must be built for it.

1. **Built into the engine: one process, N local players.** The game keeps N players in one world and draws N
   viewports. Each viewport has its own camera, HUD and input device. Console games and Minecraft Bedrock work this
   way. It is the cheapest option at run time, because there is one world in memory and one simulation, but the
   engine has to be written for it. Every UI screen has to know which player it belongs to.
   - **Stardew Valley 1.5** added split screen to a PC game that did not have it. The developer did it in the engine,
     not with a mod. All screens run in one process, and the game swaps the whole game state between players each
     tick. SMAPI mods need `PerScreen<T>` for per-player state, and update events run once per screen.
     ([SMAPI migration guide](https://wiki.stardewvalley.net/Modding:Migrate_to_Stardew_Valley_1.5),
     [SMAPI multiplayer API](https://stardewvalleywiki.com/Modding:Modder_Guide/APIs/Multiplayer))
     Before 1.5, the community's [SplitScreen mod](https://www.github.com/Ilyaki/SplitScreen) ran separate game
     windows instead.
2. **Several copies of the game, one per player (multi-instance).** Each player gets a full game instance in its
   own window. The instances use the game's normal network multiplayer to share one world, and an outside tool tiles
   the windows and gives each one its own controller. This works for any game with LAN multiplayer and costs N times
   the memory and CPU.
   - [Nucleus Co-op](https://github.com/SplitScreen-Me/splitscreenme-nucleus) is Windows only. Its input layer,
     Proto Input, replaced Universal Split Screen, whose
     [Factorio guide](https://universalsplitscreen.github.io/docs/guides/factorio) is for 0.17 on Windows.
   - [PartyDeck](https://github.com/partydeck/partydeck) (MIT, Linux and SteamOS 3.8.1+, latest v0.8.7-f) puts each
     instance in a gamescope window and tiles "up to 4 game windows per monitor" with a KWin script. Bubblewrap hides
     the other controllers' evdev files from each instance and gives each one its own profile folder. It runs native
     games through the Steam Runtime and Windows games through Proton. For Gaming Mode you add
     `GamingModeLauncher.sh` as a shortcut and disable Steam Input for it.
   - **Minecraft Java** has no split screen. Every community solution runs one instance per player: the
     [Splitscreen Support](https://modrinth.com/mod/yJgqfSDR) mod positions windows and MidnightControls or
     Controllable adds gamepad input. A [Steam Deck script](https://steamdeckhq.com/minecraft-splitscreen-on-the-steam-deck/)
     starts one instance per controller and tiles them, and it is playable with up to four players. RAM is the limit.
   - Terraria and Valheim also have no split screen. People play them split screen through Nucleus Co-op handlers,
     so it is the same multi-instance approach.
3. **A mod that fakes extra players inside one client.** The extra players are puppets: the mod moves a character
   from a second input and shows it in an extra viewport. This only works when the engine lets a mod read a second
   input device and draw a second interactive view. Games without that support do not get split screen this way.
   Stardew needed the developer, and Minecraft Java falls back to multi-instance.

Summary: when the developer did not build split screen in, the working solution has always been multi-instance.

## What Factorio 2.x allows

Checked against the Lua API for 2.1.28 (https://lua-api.factorio.com/latest/) and the wiki.

- **There is no local multiplayer.** A client has exactly one player. `LuaGameScript` has no way to create a player:
  only `get_player`, `players`, `connected_players` and admin functions such as kick and ban. A new `LuaPlayer`
  exists only when a client connects. A player has one `character`; other characters can be associated with a player
  but are not controlled by it. Factorio's "local co-op" means LAN play, and the forum's answer to split-screen
  requests is that the game "has just not been set up for same-screen multiplayer"
  ([Switch thread, 2025](https://forums.factorio.com/viewtopic.php?p=685640)).
- **Camera widgets only show.** A `camera` GUI element shows a position or follows an entity, with zoom. It has no
  click event and you cannot build through it.
- **Controller input can't be told apart.** Custom inputs have a `controller_key_sequence`, but the event carries
  only `player_index`, the input name and the cursor. It does not say which device sent it. Sticks fire like buttons,
  with no analog values. Every controller the client sees drives the same player.
- **Outside input only by UDP, and late.** `helpers.recv_udp` works with `--enable-lua-udp`, but packets enter the
  game "by means of input actions", so they arrive a tick or more later. There is no file reading, and RCON can only
  print back.
- **Lockstep.** "All instances of the game run full simulations of the entire world and only player actions are
  transferred across the network" ([wiki: Multiplayer](https://wiki.factorio.com/Multiplayer)). So **every client
  simulates the whole factory**, and a headless server is one more full simulation.
- **Hosting from a client.** `--host FILE` ("Start hosting a multiplayer game") and `--host-interactive` exist besides
  `--start-server` (headless, no graphics), along with `--mp-connect ADDRESS`, `--config PATH` and
  `--server-settings FILE` ([wiki: Command line parameters](https://wiki.factorio.com/Command_line_parameters)).
  To verify on Linux: whether `--host` respects `--server-settings`, for example with no user verification.

### Can one Factorio process host 2-3 players?

**No.** Approach 1 needs Wube to change the engine. Approach 3 can be built, but it would not be Factorio:

- Player 2 would be a character a mod moves, without a `LuaPlayer` of its own. That means no cursor, no inventory or
  crafting screen, no building placement, no blueprints and no research screen. The mod would have to rebuild all of
  Factorio's UI in Lua GUI elements, inside a camera widget that cannot be clicked.
- Player 2's controller would still drive player 1, because the client reads every pad. An outside daemon would have
  to grab player 2's pad, hide it from Factorio, and send its input over UDP, with at least a tick of extra lag.
- Character entities without a player can take `walking_state`. `mining_state` and other actions are only partly
  documented for them and would need testing.

So a hybrid of one client plus camera widgets is a toy at best. **Every player needs their own client.**

### Do we need a separate headless server?

**Probably not.** Because of lockstep, a headless server is one more full simulation on the Deck's 4 cores: three
players would mean four simulations instead of three. Player 1's client can host instead (`--host save.zip`), and
players 2 and 3 connect with `--mp-connect 127.0.0.1`.

| | Player 1 hosts (`--host`) | Headless server + N clients |
|---|---|---|
| Full simulations, 2 players / 3 players | 2 / 3 | 3 / 4 |
| Extra RAM | none | about one more game state, without graphics |
| Player 1 quits | the game ends for everyone (fine on a couch: you quit together) | the others keep playing |
| Saving on quit | autosave, or the host saves before quitting (to test: does quitting the host save?) | the server saves when it stops |
| Launch | instance 1 gets different arguments than the others | an extra windowless process outside PartyDeck |

The headless server stays as a fallback. We switch only if issue #1 shows that `--host` cannot be started cleanly
from a script, or that the game cannot be saved reliably on quit.

## Comparison for the Deck

Deck: 4 Zen 2 cores (8 threads), 16 GB shared between CPU and GPU, 1280x800 screen. Docked to a TV, usually 1920x1080.

| | 2 players | 3 players |
|---|---|---|
| CPU | 2 full simulations. Fine early and mid game. Late-game bases already strain one Deck ([forum](https://forums.factorio.com/viewtopic.php?p=680198)). | 3 simulations. Early and mid game only, unless measurements say otherwise. |
| RAM (to measure, #6) | 2 clients with low graphics settings | 3 clients: the tightest limit; low-VRAM mode and lower sprite quality are probably required |
| FPS | cap each window, e.g. at 30 with gamescope `-r 30` | cap at 30 |
| Input isolation | PartyDeck bubblewrap, one pad per instance | same, three pads; the Deck's built-in controls are player 1 |
| Handheld 1280x800 | side by side 640x800 or top/bottom 1280x400. Cramped. Which one is playable is #5. | 3 windows of about 427x800 or 640x400: **not playable**, treated as unsupported |
| Docked 1920x1080 | 960x1080 each side by side: comfortable | 3 columns of 640x1080, or 2x2 at 960x540 with one free quadrant (#5 decides) |

Factorio's simulation speed (UPS) is set by the slowest client. All clients are on the same CPU, so if the Deck
cannot keep up, the game slows down for everyone together; no one falls behind alone.

## Pieces

1. **Launcher** (`launcher/`): creates a folder per player on first run (own `config.ini` via `--config`, own
   `write-data`, own `service-username` in `player-data.json`, settings sized for that window). Starts player 1 with
   `--host <latest save>` (or a new map) and players 2-3 with `--mp-connect 127.0.0.1` once the host is listening.
   The number of players is the number of controllers, from 1 to 3.
2. **PartyDeck handler** (`partydeck/`): PartyDeck's handler schema (spec v3, `src/handler.rs`) has one `exec`, one
   `args` string and `pause_between_starts`, but no extra process and no per-instance arguments field. Plan: `exec`
   points at our wrapper script, which reads the instance number (from PartyDeck's variable interpolation or the
   profile name) and starts as host or as client. `pause_between_starts` gives the host time to start listening.
   We fork PartyDeck only if the wrapper cannot tell the instances apart.
3. **Companion mod** (`mod/couch-coop/`, Factorio 2.x, base game), loaded in every client:
   - players 2 and 3 spawn next to player 1;
   - a shared start (everyone gets the starting items);
   - "jump to / follow" another player, plus an optional small camera widget showing the others (cameras are fine for
     *looking*);
   - GUI defaults that suit a small window, where the API allows it.
4. **Setup guide** (`docs/STEAM-DECK.md`).

## Constraints that stay true

- Each client needs its own write-data folder and player name. Run with `require_user_verification = false` (local
  only).
- Steam Input must be off for the shortcut (PartyDeck's Gaming Mode requirement).
- Never touch the user's real Factorio install, saves or settings. Tests use `--config` with a folder in `.testenv/`
  (git-ignored).

## Open questions

- Can PartyDeck give each instance a different command line, through its variable interpolation or the profile
  name? (#3)
- Does `--host` start cleanly from a script on Linux, respect `--server-settings`, and save when the host quits?
  (#1, #8)
- Can several clients run from the Steam copy, or do we need the standalone build from factorio.com? PartyDeck
  normally uses Goldberg for the Steam API. (#1)
- Which layout is playable for 2 players handheld, and for 2 and 3 players on a 1080p TV? (#5)
- RAM, CPU and FPS for 2 and 3 clients on a fresh map and a mid-game save. (#6)

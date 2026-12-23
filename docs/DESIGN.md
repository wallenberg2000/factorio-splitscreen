# Design

Goal: two or three people play one Factorio world on one Steam Deck docked to a TV, each with their own controller,
character, inventory and part of the screen. It starts from Gaming Mode with one shortcut and needs no keyboard.

> **Decided 2026-12-21, overrides the text below:** exactly two players (#29), and both start on the main menu, where
> whoever picks a world hosts it (#28). Leaving no longer restarts anything (#25, #26): both
> games keep running, and the one who stays gets the whole screen. The host handover below is only the fallback. The parts about three players and "player 1 hosts" are kept as research.

**Recommendation (2026-12-18):** one Factorio client per player, tiled by PartyDeck, and **player 1's client hosts
the game** (`--host`). No separate headless server unless testing shows we need it. When player 1 wants to stop,
a **host handover** saves the world and lets player 2 take over as host, so the others keep playing. Split screen is
played docked to a TV only. A companion mod (`couch-coop`) handles the shared start and the handover. The reasoning
follows.

## Decisions from the user (2026-12-18)

- Factorio is owned on Steam and linked to factorio.com. First plan was the standalone build from factorio.com.
  Revised the same day after the update wish: prefer the **Steam install's binary**, so Steam keeps Factorio up to
  date, with the standalone build as fallback (see "Updates").
- Split screen is played **only docked to a 4K TV (3840x2160)** (user decision 2026-12-18). Handheld is single player
  and outside this project, and all players use external controllers.
- **Seamless borderless windows (no borders, cannot be broken in settings):** Each client must fill its tile
  edge-to-edge with zero window borders or titlebars, and changing settings inside Factorio must not be able to break
  the borders or layout.
- Controllers: Xbox, PlayStation and 8BitDo pads, including two of the same model. So isolation must work per
  device, not per vendor/product ID (bubblewrap, not SDL hints).
- Player 1 leaving should not have to end the game: if possible, the others keep playing (host handover, below).
  Hosting on one of the Pis was suggested; see "Hosting on a Pi" for why it is an option, not the default.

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

#### How hard would a real single-instance version be? (asked 2026-12-18)

The only gain would be speed: one simulation instead of two or three. Factorio is closed source, so there are only
three routes, and none of them is realistic for this project:

| Route | What it takes | Verdict |
|---|---|---|
| Wube adds local multiplayer | An engine change: N local players, N viewports, per-player input and GUI. Wube has never planned this; the forum answer is that the game "has just not been set up" for it. | Not in our hands. |
| Patch the game binary | Reverse-engineer the renderer, input and GUI code, and redo it after every Factorio update. The terms of use forbid it, and one mistake desyncs or corrupts saves. | No. |
| Puppet mod (approach 3) | Factorio's main view always covers the whole screen and is centred on player 1, so **both** players would have to be camera widgets, and the mod would have to rebuild everything a player does: cursor, building placement with all of Factorio's rules, mining, inventories, crafting, blueprints, the map, research. Input from outside over UDP, so every action is late. | Months of work for a clumsy imitation that breaks with every Factorio update. |

If the Deck turns out too slow for three clients, the answer is lower settings or a smaller base, not a single
instance.

### Do we need a separate headless server?

**Probably not.** Because of lockstep, a headless server is one more full simulation on the Deck's 4 cores: three
players would mean four simulations instead of three. Player 1's client can host instead (`--host save.zip`), and
players 2 and 3 connect with `--mp-connect 127.0.0.1`.

| | Player 1 hosts (`--host`) | Headless server + N clients |
|---|---|---|
| Full simulations, 2 players / 3 players | 2 / 3 | 3 / 4 |
| Extra RAM | none | about one more game state, without graphics |
| Player 1 quits | the game ends for everyone (fine on a couch: you quit together) | the others keep playing |
| Saving on quit | the handover (below) saves first | the server saves when it stops |
| Launch | instance 1 gets different arguments than the others | an extra windowless process outside PartyDeck |

### Host handover: player 1 leaves, the others keep playing

Factorio has no host migration, but a save plus a quick reload gets the same result:

1. Player 1 picks "leave" in the couch-coop mod (a shortcut or button).
2. The mod saves the world under a fixed name (`game.auto_save("couch-handover")`, which is in the 2.x API; to test whether it works in multiplayer, with the host's `/server-save` command as a fallback) into a saves
   folder all players share.
3. The launcher sees the save, closes player 1's client, restarts player 2's client with `--host couch-handover`,
   and reconnects player 3 to it.
4. Players keep their characters and inventories, because Factorio keys them by player name, and every client has a
   fixed name.

The cost is a reload of a few seconds to a minute (to measure). Autosave every few minutes also covers a crash or a
closed window. The headless server is the other way to let players keep playing, but it costs one more full
simulation for the whole session.

### Hosting on a Pi

Possible since Factorio 2.1: there is an official ARM64 headless build (stable 2.0 had only x86-64), and Wube names
the Raspberry Pi 5 as a server target. It helps less than it seems:

- **It does not make the Deck any faster.** With lockstep, every client on the Deck still simulates the whole world.
  The Pi would only add a fourth simulation somewhere else.
- **The slowest machine sets the game speed.** A Pi 5 is slower than the Deck's CPU, and the media Pi is already busy
  with other services. In the late game the Pi would slow down everyone.
- It does give two things: the world keeps running when the Deck is off, and the save lives off the Deck.

So it is an option to test later, not the default. Handover gets the "others keep playing" part without it.

The headless server stays as a fallback. We switch only if issue #1 shows that `--host` cannot be started cleanly
from a script, or that the game cannot be saved reliably on quit.

## Comparison for the Deck

Deck: 4 Zen 2 cores (8 threads), 16 GB shared between CPU and GPU. Split screen is docked only, usually at 1920x1080.

| | 2 players | 3 players |
|---|---|---|
| CPU | 2 full simulations. Fine early and mid game. Late-game bases already strain one Deck ([forum](https://forums.factorio.com/viewtopic.php?p=680198)). | 3 simulations. Early and mid game only, unless measurements say otherwise. |
| RAM (to measure, #6) | 2 clients with low graphics settings | 3 clients: the tightest limit; low-VRAM mode and lower sprite quality are probably required |
| FPS | cap each window, e.g. at 30 with gamescope `-r 30` | cap at 30 |
| Input isolation | PartyDeck bubblewrap, one external pad per instance | same, three pads |
| Docked 1920x1080 | **Default:** 1920x540 top/bottom at 100% UI scale (optional: 960x1080 side by side at 75% UI scale) | **Default:** PartyDeck's 1+2 split — player 1 on top at 1920x540 (100% UI scale), players 2 & 3 on the bottom at 960x540 each (75% UI scale) |
| Handheld 1280x800 | not supported (user decision); 640x800 would be cramped | not supported; about 427x800 each |

Factorio's simulation speed (UPS) is set by the slowest client. All clients are on the same CPU, so if the Deck
cannot keep up, the game slows down for everyone together; no one falls behind alone.

### Screen layouts on a 1080p TV (measured on Factorio 2.1.25, controller mode)

Tested windowed with `--config` pointing at `.testenv/` and `input-method=game-controller`, checking HUD,
entity tooltips, Character/Crafting GUI, and Remote view / Map across all candidate sizes:

- **Minimum window size:** Factorio 2.1.25 accepts `1920x540`, `960x1080`, `960x540`, and `640x1080` without
  clamping (even a `500x400` probe is accepted).
- **Controller-mode HUD:** In `game-controller` mode there is no wide bottom keyboard quickbar — only the compact
  weapon/armor block at bottom-left and the radial quick panel (`LT + ...`). The real width constraint is the
  Character/Crafting screen (`~1245 px` wide at 100% UI scale) and the right sidebar (research prompt, minimap,
  entity tooltip, `~260 px` wide at 100% scale).
- **PartyDeck's built-in tiling:** Both `res/splitscreen_kwin.js` (horizontal) and `res/splitscreen_kwin_vertical.js`
  (vertical) tile 3 instances the same way: **player 1 gets the full top half (`1920x540`) and players 2 & 3 get the
  two bottom quadrants (`960x540` each)**. There is no wasted fourth quadrant and no custom KWin script needed.
  Both scripts also hook `workspace.windowRemoved.connect(gamescopeSplitscreenDelayed)`, which should re-tile the
  remaining players after a host handover closes player 1's window (**to verify on the Deck**).

| Window | UI scale that fits | Main GUI (Character/Crafting) | Map / HUD / Tooltips | Verdict |
|---|---|---|---|---|
| `1920x540` | **100%** | Fits completely with margins | Right sidebar is ~14% of width; tall entity tooltips scroll inside sidebar (fit without scroll at 75%) | **2p default** & **3p player 1** — full native 1080p readability from the couch |
| `960x1080` | **75%** (100% clips right Character panel) | Fits cleanly at 75% | Entity tooltips fit without scrolling; taller viewport | Viable **2p optional** vertical split (`splitscreen_kwin_vertical.js`) |
| `960x540` | **75%** (100% clips right Character panel) | Fits cleanly at 75% | 16:9 aspect ratio; Remote view, minimap and entity tooltip all fit cleanly | **3p players 2 & 3** (PartyDeck bottom quadrants) |
| `640x1080` | **50%** (100% cuts Crafting in half; HUD sidebar eats ~40% width) | Only fits at 50% scale | Text and icons are half size — unreadable from a couch; not in PartyDeck's KWin scripts | **Rejected** |

- **2 players default:** **Top/bottom `1920x540` at 100% UI scale** (PartyDeck default `splitscreen_kwin.js`).
  Players keep native 1080p text size from the couch. Side-by-side `960x1080` at 75% UI scale stays a clean option.
- **3 players default:** **PartyDeck's native 1+2 layout** — player 1 (host) at `1920x540` (100% UI scale) on top,
  players 2 and 3 at `960x540` (75% UI scale) on the bottom. Uses 100% of the TV with zero PartyDeck changes, and
  avoids both the unreadable 50% scale of `640x1080` columns and the wasted quadrant of a 2x2 grid.

#### 4K TV (3840x2160) & seamless borderless lock (user decision 2026-12-18)

- **4K TV output:** On a 4K TV, running the Deck's docked output at 4K gives PartyDeck's 1+2 split `3840x1080` (P1)
  and two `1920x1080` quadrants (P2/P3), where all 3 players can run at 100%+ UI scale. However, rendering 2–3 native
  4K-scaled Factorio clients may strain the Deck's GPU/VRAM (#6), so the recommended default is **1080p internal
  render upscaled cleanly to 4K by gamescope/SteamOS** (giving the exact 1080p layout above with 1080p GPU cost),
  with native 4K tiles (`3840x1080` / `1920x1080`, 100% UI scale for all 3) as an option if #6 shows the Deck handles
  it.
- **Seamless, borderless, tamper-proof windows:**
  1. PartyDeck's KWin script sets `noBorder = true` and tiles every gamescope window flush edge-to-edge (`0.0`, `0.5`,
     `1.0`) with zero gaps or titlebars.
  2. Inside each gamescope container, Factorio runs fullscreen (`full-screen=true`), so Factorio itself has no window
     decorations and cannot escape or resize its tile.
  3. On **every launch**, the launcher re-enforces `full-screen=true`, `input-method=game-controller`, and the
     per-player `custom-ui-scale` / `automatic-ui-scale=false` in each player's `config.ini` before starting Factorio.
     Even if a player toggles fullscreen or resolution inside Factorio's settings menu, gamescope confines the window
     during the session and the launcher resets `config.ini` cleanly on the next start.

Screenshots (all captured in Factorio 2.1.25 controller mode):

- `1920x540` at 100% — [HUD & tooltip](images/layout-1920x540-100pct-hud.jpg), [Character/Crafting](images/layout-1920x540-100pct-inv.jpg)
- `960x1080` at 75% — [Character/Crafting](images/layout-960x1080-75pct-inv.jpg)
- `960x540` at 75% — [Character/Crafting](images/layout-960x540-75pct-inv.jpg), [Remote view / Map](images/layout-960x540-75pct-map.jpg)
- `640x1080` at 50% (rejected) — [Character/Crafting](images/layout-640x1080-50pct-inv.jpg)

## Pieces

1. **Launcher** (`launcher/`): creates a folder per player on first run (own `config.ini` via `--config`, own
   `write-data`, own `service-username` in `player-data.json`, settings sized for that window). Starts player 1 with
   `--host <latest save>` (or a new map) and players 2-3 with `--mp-connect 127.0.0.1` once the host is listening.
   The number of players is the number of external controllers, 2 or 3. The launcher also does the host handover.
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
   - the "leave" action that saves for the host handover;
   - GUI defaults that suit a small window, where the API allows it.
4. **Updater** (`launcher/update.sh`), see below.
5. **Setup guide** (`docs/STEAM-DECK.md`).

## Updates: install once, update by itself

Wish (2026-12-18): one install on the Deck, then new versions arrive without visiting websites or downloading by
hand. Two things need updating: **our project** (mod, launcher, PartyDeck handler, the pinned PartyDeck version) and
**Factorio itself**.

### Our project: the Deck pulls a release from GitHub when the shortcut starts

```
Claude/Gemini merge to main on Gitea (Pi)
  → tag v0.x on Gitea
  → Gitea push mirror copies it to GitHub (automatic)
  → GitHub Actions builds factorio-splitscreen-v0.x.tar.gz + checksum, attaches them to a GitHub release
  → next time the Gaming Mode shortcut starts, update.sh on the Deck finds the new release, installs it, then starts the game
```

- **Pull at launch, not push.** The Deck is often asleep or away from home, so the Pi pushing to it over SSH would
  miss it. The shortcut runs `update.sh` first: one API call to GitHub with a 3-second timeout. If there is a new
  release, it downloads it, checks the checksum, unpacks it into `releases/v0.x/` and switches a `current` link to
  it. If the Deck is offline or anything fails, it starts the version it already has. The previous version stays on
  disk for a rollback.
- **Why GitHub and not the Pi directly.** Gitea is tailnet-only. The Deck would need Tailscale, which is fiddly on
  SteamOS (the system part is read-only and reset by SteamOS updates). GitHub is reachable from anywhere, so the
  Deck also updates at a friend's place. The Pi stays the main repo; the push mirror does the rest.
- **Only tagged releases** reach the Deck, not every push to main. A `channel` file on the Deck can switch to
  `dev` (latest main) for testing.
- **Everything lives in the home folder** (`~/factorio-splitscreen/`), which SteamOS updates do not touch. No root,
  no system packages: `update.sh` uses only `curl` and `tar`, which SteamOS ships.
- **One-time install:** in Desktop Mode, open Konsole and paste one line (`curl … install.sh | bash`). It sets up
  the folder, adds the Gaming Mode shortcut and downloads PartyDeck. After that, the Deck needs no keyboard again.
- **The release says what it needs:** a `manifest.json` lists our version, the PartyDeck version to use, and the
  Factorio version it was tested with. `update.sh` fetches the right PartyDeck AppImage by itself.
- **Private repo:** the Deck needs a read-only token for this one repo (a fine-grained GitHub token, stored once
  during install), or the repo is made public. There are no secrets in it, so public would be simplest.

### Factorio itself: let Steam do it

Updating the standalone build by script is unreliable: Wube's download "API" is documented as scraping, and users
report CAPTCHAs and 403 errors when downloading with a token
([wiki: Download API](https://wiki.factorio.com/Download_API),
[forum](https://forums.factorio.com/viewtopic.php?p=619724)). Steam already keeps Factorio up to date on the Deck.

Revised plan: the launcher runs the **Steam install's Linux binary** directly
(`~/.local/share/Steam/steamapps/common/Factorio/bin/x64/factorio`), one process per player, each with its own
`--config`. All players use the same install, so their versions always match. To keep a Factorio update from
breaking the mod, the user can pick a fixed version branch in Steam (Factorio offers them under Betas), and the
manifest says which version is tested. To verify in #1: whether the Steam binary starts 2-3 times without Steam
launching it, and with PartyDeck's bubblewrap. The fallback is the standalone build from factorio.com, downloaded
once by hand and updated through the game's own built-in updater.

## Constraints that stay true

- Each client needs its own write-data folder and player name. Run with `require_user_verification = false` (local
  only).
- Steam Input must be off for the shortcut (PartyDeck's Gaming Mode requirement).
- Never touch the user's real Factorio install, saves or settings. Tests use `--config` with a folder in `.testenv/`
  (git-ignored).

### Saves, continue, new world, and clean quit (#8)

- **Isolated per-player saves + canonical store:** Each player keeps its own `players/pN/data/saves/` folder so
  multiple clients can never write `_autosave*.zip` to the same file simultaneously. Canonical worlds live in
  `~/factorio-splitscreen/saves/`, and the launcher atomically copies only the **host's** newest save (handover,
  quit, or latest autosave) back into `~/factorio-splitscreen/saves/` on handover or session exit.
- **`--host` does not save on quit (tested on Factorio 2.1.25):** Closing a `--host` client window (`SIGTERM` /
  `WM_CLOSE`) exits without saving the world. Two layers prevent lost progress:
  1. **Autosave crash insurance:** `autosave-interval=10` minutes and `autosave-slots=5` enforced in `config.ini`
     and `server-settings.json` (avoids frequent mid-game save freezes on the Deck while still capping crash loss).
  2. **Explicit Save & Quit / Leave & Handover in `couch-coop`:** Calls `game.auto_save("couch-quit")` or
     `game.auto_save("couch-handover")` (verified blocking in multiplayer on Factorio 2.1.25: writes
     `_autosave-couch-handover.zip` in ~50 ms on a fresh map), then writes a next-tick signal file via
     `helpers.write_file(...)` which only runs after the save is flushed to disk. The launcher watches for that
     signal and closes/hands over cleanly.
- **Which save the new host loads (Claude's fix, 2026-12-18):** The new host loads the departing host's own
  `players/pN/data/saves/_autosave-couch-handover.zip`. That file is complete as soon as the signal exists. Before
  the fix, the new host loaded the shared copy, and could get there before the copy was finished. A handover save
  more than 2 minutes older than the signal file is a leftover from an earlier session and is skipped. Then the
  newest save is used. The new host is the lowest-numbered player still running (`state/alive-pN` markers), not
  simply "player 2", so it still works when player 2 has already left. Tests: `launcher/tests/saves_test.sh`.
- **Continue vs New map (`launcher/saves.sh`):**
  - **Continue (default):** Picks the newest `.zip` in `~/factorio-splitscreen/saves/` **and in every player's
    `saves/` folder** (excluding `*.tmp.zip`), so manual saves, autosaves, clean-quit and handover saves are all
    picked up. After a crash or a dead battery, the host's latest autosave has not been copied to the shared folder
    yet, and it is still found. If no save exists yet, a new world is created.
  - **New world (`--new`):** Creates `world-YYYYMMDD-HHMMSS.zip` via `factorio --create` without overwriting older
    worlds. Controller-only flow: the Gaming Mode shortcut defaults to Continue, with an optional "New World"
    shortcut or menu option.

### Steam binary vs standalone build (measured on Factorio 2.1.25)

Tested launching 3 simultaneous Steam `factorio.exe` instances on Windows with `--config`:
- Without `SteamAppId=427520`, the Steam binary immediately exits with `Steam requires game restart, restarting...`.
- With `SteamAppId=427520` and Steam running, Factorio loads **Steam Cloud `player-data.json`**, overriding every
  instance's local `service-username` with the same Steam account name and loading the user's real cloud host
  settings (`UserVerificationMissing` / `PasswordMissing`).
- **Implication:** On SteamOS inside PartyDeck's bubblewrap, #1 must verify whether isolating Steam's IPC socket
  makes the Steam binary fall back cleanly to local `player-data.json`. If not, the **standalone DRM-free Linux
  build** from factorio.com (no Steam API, no Steam Cloud) is required. `launcher/common.sh` checks the standalone
  build first (`~/factorio-splitscreen/factorio/bin/x64/factorio`) and falls back to the Steam install.

## Open questions

- Does the Steam Linux binary inside PartyDeck's bubblewrap (`use_goldberg: true`, `steam_appid: 427520`) avoid
  Steam Cloud username collision and start 2-3 times cleanly, or do we require the standalone build? (#1, #11)
- How long does the handover reload take on a mid-game save on the Deck? (#10)
- RAM, CPU and FPS for 2 and 3 clients on a fresh map and a mid-game save on the Deck. (#6)
- Public repo or a read-only token on the Deck? (#11)

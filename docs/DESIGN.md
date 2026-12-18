# Design

Goal: two people play one Factorio world on one Steam Deck, each with a controller, each with half the screen.
It must start from Gaming Mode with one shortcut and not need a keyboard.

## Constraints

- **The mod API cannot do split screen.** A Factorio client renders one player and reads one input device. Camera GUI
  elements can show another place on the map, but they cannot take a second player's input. So the split happens
  outside the game, with two clients.
- **Two clients need a server.** Same machine, so a local server on `127.0.0.1`. Running it headless (`--start-server`)
  keeps both clients equal: neither player is "the host", and closing one client does not end the game.
- **Each client needs its own folder.** Factorio locks its write-data folder, and settings and the player name live
  there. One `config.ini` per player (`--config`), each pointing `write-data` at its own folder.
- **Each client needs its own name.** The server rejects two players with the same name. Set `service-username` per
  player folder, and run the server with `require_user_verification = false` (LAN only).
- **Controllers.** Factorio 2.x has controller support. With two clients, each must only see its own controller,
  otherwise both react to every button. SDL's device-ignore hints filter by vendor and product ID, which fails when
  both controllers are the same model. PartyDeck solves this with bubblewrap: it hides the other evdev devices from
  each instance. Steam Input must be off for the shortcut (PartyDeck's own Gaming Mode note).
- **Steam.** On the Deck, Factorio is a native Linux game. The standalone build from factorio.com (free for owners,
  no DRM) avoids running two Steam instances of one game. To verify: whether the Steam copy can be started twice
  directly, and whether that is simpler.
- **Performance.** Deck: 16 GB shared RAM, 4 cores. Two clients plus a server must fit. Expect to need low-VRAM mode,
  lower sprite quality and a capped UPS/FPS per client. To measure.
- **Screen.** 1280x800. Side by side gives each player 640x800; top and bottom gives 1280x400. The Factorio GUI at the
  smallest UI scale may not fit either. To measure, then pick the default.

## Pieces

1. **Launcher** (`launcher/`): creates the two player folders on first run, starts the server with the last save
   (or a new map), waits until it listens, starts both clients with `--mp-connect`, and shuts the server down cleanly
   (saving) when both clients have quit.
2. **PartyDeck handler** (`partydeck/`): does the same through PartyDeck, which adds window tiling, controller
   isolation and a Gaming Mode entry. If PartyDeck cannot start a server alongside the instances, the launcher starts
   it and the handler only starts clients.
3. **Companion mod** (`mod/couch-coop/`): runs on the server and both clients.
   - Second player spawns next to the first, not at a random spot.
   - Per-player settings that suit half a screen (zoom limits, tooltips, smaller alerts) where the API allows.
   - Optional shared inventory or "follow" shortcuts for a player who falls behind; decide in an issue.
4. **Setup guide** (`docs/STEAM-DECK.md`): Desktop Mode install, the shortcut, controllers, troubleshooting.

## Open questions

- Does PartyDeck's handler format let us start a third, windowless process (the server)?
- Can both clients run the Steam copy, or do we require the standalone build?
- Which split (side by side or top and bottom) is playable at the Deck's resolution?
- How much RAM do two clients plus a server need on a mid-game save?

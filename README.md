# factorio-splitscreen

Couch co-op Factorio on one Steam Deck with two controllers: two players, one screen split in half, one shared factory.

**Status:** planning. Nothing runs yet; the work is tracked as issues on Gitea.

## Why this is not just a mod

Factorio has no local multiplayer, and the mod API cannot draw a second player's view or read a second controller.
So split screen has to happen outside the game: run **two Factorio clients** side by side, each in its own window with
its own controller, both connected to **one local server** on the same Deck. A small companion mod (`couch-coop`) then
makes that comfortable: players spawn together, UI that fits half a screen, a shared start.

```
Steam Deck (Gaming Mode shortcut)
 ├─ factorio --start-server   (headless, no window: owns the world and the saves)
 ├─ client 1  ── gamescope window, left half  ── Deck controls / controller 1
 └─ client 2  ── gamescope window, right half ── controller 2
```

## What we build on

- **[PartyDeck](https://github.com/partydeck/partydeck)** (MIT): split-screen launcher for Linux and SteamOS. It runs
  several game instances in gamescope windows, tiles them, and uses bubblewrap so each instance only sees its own
  controller and gets its own save and settings folder. It works in Gaming Mode. We will add a Factorio handler for it,
  and fork it only if the handler system cannot do what we need.
- **Factorio itself**: `--config` for a separate settings and write-data folder per player, `--start-server` for the
  local server, `--mp-connect 127.0.0.1` for the clients. Each client needs its own player name.

Nothing existing could simply be forked: there is no Factorio split-screen mod, the Universal Split Screen guide targets
Factorio 0.17 on Windows, and *Split coop* on the mod portal is a two-team map mod, not split screen.
Details and open questions: [docs/DESIGN.md](docs/DESIGN.md).

## Layout (planned)

| Path | What |
|---|---|
| `mod/couch-coop/` | The companion Factorio mod |
| `launcher/` | Scripts that start the server and both clients (with and without PartyDeck) |
| `partydeck/` | The PartyDeck handler for Factorio |
| `docs/` | Design and the Steam Deck setup guide |

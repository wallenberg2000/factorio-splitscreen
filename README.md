# factorio-splitscreen

Couch co-op Factorio on one Steam Deck docked to a TV: two or three players, each with their own controller,
character and part of the screen, in one shared factory.

**Status:** first version written (launcher, mod, PartyDeck handler, updater); not yet tested on a Steam Deck. The work is tracked as issues on Gitea.

## How it works

Factorio has no local multiplayer: one game client is one player, and the mod API cannot add a second player, tell
two controllers apart or make a second view you can build in. So, like every PC game that got split screen without
the developer's help (Minecraft Java, Stardew before 1.5, anything run through Nucleus Co-op), each player gets their own
**Factorio client** in its own window with its own controller. **Player 1's client hosts** the game, and the
others join it over `127.0.0.1`. There is no extra server process, because in Factorio's lockstep multiplayer every
client already simulates the whole world. A small companion mod (`couch-coop`) handles a shared start, spawning
together, following each other, and the host handover.

```
Steam Deck docked to a TV (Gaming Mode shortcut → PartyDeck)
 ├─ client 1  --host <save>              gamescope window  ── controller 1
 ├─ client 2  --mp-connect 127.0.0.1     gamescope window  ── controller 2
 └─ client 3  --mp-connect 127.0.0.1     gamescope window  ── controller 3
```

Split screen is played docked to a TV. When player 1 leaves, player 2 takes over as host and the others keep
playing. The research behind this and the comparison of the options are in [docs/DESIGN.md](docs/DESIGN.md).

## What we build on

- **[PartyDeck](https://github.com/partydeck/partydeck)** (MIT): split-screen launcher for Linux and SteamOS. It runs
  game instances in gamescope windows, tiles them, and uses bubblewrap so each instance only sees its own
  controller and gets its own save and settings folder. It works in Gaming Mode. We add a Factorio handler and fork
  PartyDeck only if a handler cannot start player 1 differently from the others.
- **Factorio itself**: `--config` for separate settings and a separate write-data folder per player, `--host` for
  player 1, and `--mp-connect 127.0.0.1` for the others. Each client needs its own player name.

## Layout (planned)

| Path | What |
|---|---|
| `mod/couch-coop/` | The companion Factorio mod |
| `launcher/` | Scripts that start the clients (with and without PartyDeck) |
| `partydeck/` | The PartyDeck handler for Factorio |
| `docs/` | Design and the Steam Deck setup guide |

## Repositories

Gitea (`origin`, main): https://<private Gitea>/dr2k/factorio-splitscreen. GitHub mirror (`github`):
https://github.com/wallenberg2000/factorio-splitscreen (private).

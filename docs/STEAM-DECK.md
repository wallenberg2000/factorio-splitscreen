# Steam Deck Setup Guide (2 Players, Docked to a 4K TV)

This guide sets up seamless, borderless two-player split-screen Factorio on a Steam Deck docked to a TV.
You only need Desktop Mode **once** — after that, everything runs from a single Gaming Mode shortcut with controllers only, and updates arrive automatically.

---

## What you need

- A **Steam Deck** (SteamOS 3.8.1+ recommended) + dock connected to your **4K TV**.
- **Factorio 2.x** installed on the Deck (via Steam; standalone DRM-free Linux build from factorio.com is supported as a fallback if needed).
- **2 external controllers** (Xbox, PlayStation, or 8BitDo — even two of the exact same model work).
- An internet connection for the one-time install (offline play works afterwards).

---

## Step 1: Enter Desktop Mode (one-time)

1. Press the **STEAM** button → **Power** → **Switch to Desktop**.
2. Open **Konsole** (click the Steam Deck icon in the bottom-left corner → **System** → **Konsole**).

---

## Step 2: Run the one-line installer

Close Steam first (Steam menu → Exit), so the installer can set up Steam for you. Then paste this line into
Konsole and press Enter (a USB keyboard helps, or the on-screen keyboard with `STEAM + X`):

```bash
curl -fsSL https://raw.githubusercontent.com/wallenberg2000/factorio-splitscreen/main/install.sh | bash
```

This creates `~/factorio-splitscreen/`, downloads the latest release and the pinned PartyDeck version for
SteamOS, and sets up Steam:

- **Factorio's own Steam tile** gets the launch options `~/factorio-splitscreen/start.sh %command%`. With one
  controller (or none) Factorio starts exactly as before; with 2 controllers it opens split screen.
- A **Factorio Split-Screen (New World)** shortcut starts split screen on a fresh world (old saves are kept).

Nothing outside your home folder is changed, so SteamOS updates never wipe it. If Steam was still running, the
installer says so: close Steam and run the line again. After this you never need Desktop Mode again; updates
install themselves when you start the game.

---

## Step 3: Back to Gaming Mode

Double-click **Return to Gaming Mode** on the desktop. Steam Input stays as it is: PartyDeck ignores Steam's
virtual controllers and reads the real ones.

---

## Step 4: Pair your controllers & dock to the TV

1. Dock the Steam Deck to your **4K TV**.
   - **Recommended TV output:** Under **Settings → Display**, `1920x1080 @ 60Hz` gives the best performance for two simultaneous Factorio clients while upscaling cleanly to 4K. (You can also test native `3840x2160` if your base is small.)
2. Pair **2 external controllers** via **Settings → Bluetooth** (or plug them into the dock via USB):
   - **Xbox controllers:** Hold the sync button until the Xbox logo flashes rapidly, then pair.
   - **PlayStation (DualSense / DualShock 4):** Hold **Create/Share + PS** until the lightbar blinks rapidly, then pair.
   - **8BitDo controllers:** Use **XInput mode** (usually `X + Start` or mode switch `X`) for the most reliable button prompts; Switch mode (`Y + Start`) also works.
   - **Duplicate models:** Two identical pads work fine — PartyDeck isolates each controller per Linux input device (`/dev/input/event*` + `hidraw`) using bubblewrap, not by vendor/product ID.

---

## Step 5: Play!

1. Turn on 2 controllers, then start **Factorio** from its normal Steam tile. A third controller is ignored.
   - Updates are checked first (a few seconds; starts right away when offline) and used at once.
2. Both halves open on Factorio's **main menu**, without pressing anything. (If the PartyDeck join screen shows
   instead: both press **A**, then **Start**.)
   - The same brand always gets the same side: PlayStation, Xbox, 8BitDo, then others, from left to right. To
     change it, put for example `COUCH_SEAT_ORDER="8bitdo playstation xbox other"` in
     `~/factorio-splitscreen/settings.env`.
3. **Either player loads or starts a world.** That game reopens for both, and the other player joins by itself. Go
   back to the main menu to pick another one.
4. **A controller went off, or someone takes a break?** After 10 seconds the other player gets the whole screen. Their
   game keeps running and their character cannot be hurt. Turn the controller back on and both halves are back within
   about a second, without loading.
5. **Playing together (`couch-coop` mod):**
   - A new player spawns right next to the other one with starter items.
   - Use the compact top-left Co-op bar:
     - **Jump:** Teleport next to another player if you get separated.
     - **Cam:** Toggle a small read-only camera window following another player.
     - **Leave:** The other player gets the whole screen. Press **A** or **Start** to come back.
     - **Save & Quit:** Saves the world as `<world> (split screen)` and closes both (recommended instead of force-closing, since `--host` does not auto-save on window close; regular autosaves also run every 5 minutes).
6. **Continuing next time:** Start Factorio again with 2 controllers on and load `<world> (split screen)`.
   When everyone has quit, Steam goes back to the library by itself.

---

## Standalone Factorio fallback (if Steam binary has issues)

By default, the launcher uses your Steam install of Factorio (and PartyDeck's Goldberg isolation keeps each player's username separate). If you ever need the DRM-free standalone Linux build instead:
1. Download the Linux `.tar.xz` from [factorio.com/download](https://www.factorio.com/download) (free for Steam owners after linking your account).
2. Extract it to `~/factorio-splitscreen/factorio/` so `~/factorio-splitscreen/factorio/bin/x64/factorio` exists.
3. The launcher detects it automatically on next launch.

---

## Troubleshooting

- **No minimap when opening a split-screen save in normal Factorio:** the split-screen mod hides Factorio's own
  minimap and draws a shared one. Saves made with **Save & Quit** have it switched on again; saves made by hand from
  Factorio's own menu don't. Use Save & Quit for worlds you also play alone.
- **One controller moves two characters:** PartyDeck must read only real controllers. Its default setting ignores Steam's virtual ones; check that it was not changed in PartyDeck's settings.
- **The second player gets "Username already taken" or "User verification missing":** Make sure `use_goldberg` is enabled in `partydeck/handler.json` (default), or switch to the standalone Factorio build above.
- **Game feels sluggish:** Check **Settings → Display** is set to `1920x1080` (not native 4K), and optionally cap FPS to 30 in the Deck's Quick Access Menu (`...` button → Performance).
- **An update broke something (rollback):** In Desktop Mode Konsole, run:
  ```bash
  ~/factorio-splitscreen/current/launcher/update.sh --rollback
  ```
- **Switch to the `dev` channel for testing:**
  ```bash
  echo dev > ~/factorio-splitscreen/channel
  ```
  (Delete that file to return to stable releases.)

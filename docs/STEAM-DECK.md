# Steam Deck Setup Guide (2–3 Players, Docked to a 4K TV)

This guide sets up seamless, borderless 2–3 player split-screen Factorio on a Steam Deck docked to a TV.
You only need Desktop Mode **once** — after that, everything runs from a single Gaming Mode shortcut with controllers only, and updates arrive automatically.

---

## What you need

- A **Steam Deck** (SteamOS 3.8.1+ recommended) + dock connected to your **4K TV**.
- **Factorio 2.x** installed on the Deck (via Steam; standalone DRM-free Linux build from factorio.com is supported as a fallback if needed).
- **2 or 3 external controllers** (Xbox, PlayStation, or 8BitDo — even two or three of the exact same model work).
- An internet connection for the one-time install (offline play works afterwards).

---

## Step 1: Enter Desktop Mode (one-time)

1. Press the **STEAM** button → **Power** → **Switch to Desktop**.
2. Open **Konsole** (click the Steam Deck icon in the bottom-left corner → **System** → **Konsole**).

---

## Step 2: Run the one-line installer

Paste this line into Konsole and press Enter (you can use a USB keyboard, or the on-screen keyboard with `STEAM + X`):

```bash
curl -fsSL https://raw.githubusercontent.com/wallenberg2000/factorio-splitscreen/main/install.sh | bash
```

*(The repository is private for now. Instead of the line above, run these two lines. The first asks for your
read-only GitHub token (see below) without showing it; the second installs.)*

```bash
read -rsp "GitHub token: " T; echo
curl -fsSL -H "Authorization: Bearer $T" https://raw.githubusercontent.com/wallenberg2000/factorio-splitscreen/main/install.sh | GITHUB_TOKEN="$T" bash
```

*The token: on github.com go to Settings → Developer settings → Fine-grained tokens → Generate new token.
Repository access: only `wallenberg2000/factorio-splitscreen`. Permissions: Contents **read-only**. It is saved
once in `~/factorio-splitscreen/github-token` and used for automatic updates.*

*Already installed without a token (for example over SSH)? No terminal needed: create the token in the Deck's
browser and copy it, then open the app **Factorio Split-Screen: Enter update token** (Desktop Mode application
menu → Games), paste, press OK. It checks the token with GitHub, saves it, and installs the latest release.*

This creates `~/factorio-splitscreen/`, downloads the latest release and the pinned PartyDeck version for SteamOS, installs the `couch-coop` mod and Factorio handler, and creates a **Factorio Split-Screen** app entry. Nothing is modified outside your home folder, so SteamOS updates will never wipe it.

---

## Step 3: Add the Gaming Mode shortcut & turn Steam Input OFF

1. Still in Desktop Mode, open **Steam**.
2. Click **Games** (top menu) → **Add a Non-Steam Game to My Library…**.
3. Check **Factorio Split-Screen** (or click **Browse…** and pick `~/factorio-splitscreen/current/launcher/gaming-mode.sh`) → **Add Selected Programs**.
4. **CRITICAL — Disable Steam Input** (otherwise Steam merges controllers and breaks per-player isolation):
   - Right-click **Factorio Split-Screen** in Steam → **Properties…** → **Controller**.
   - Set **Override for Factorio Split-Screen** to **Disable Steam Input**.
5. Double-click **Return to Gaming Mode** on the desktop.

---

## Step 4: Pair your controllers & dock to the TV

1. Dock the Steam Deck to your **4K TV**.
   - **Recommended TV output:** Under **Settings → Display**, `1920x1080 @ 60Hz` gives the best performance for 2–3 simultaneous Factorio clients while upscaling cleanly to 4K. (You can also test native `3840x2160` if your base is small.)
2. Pair **2 or 3 external controllers** via **Settings → Bluetooth** (or plug them into the dock via USB):
   - **Xbox controllers:** Hold the sync button until the Xbox logo flashes rapidly, then pair.
   - **PlayStation (DualSense / DualShock 4):** Hold **Create/Share + PS** until the lightbar blinks rapidly, then pair.
   - **8BitDo controllers:** Use **XInput mode** (usually `X + Start` or mode switch `X`) for the most reliable button prompts; Switch mode (`Y + Start`) also works.
   - **Duplicate models:** Two or three identical pads work fine — PartyDeck isolates each controller per Linux input device (`/dev/input/event*` + `hidraw`) using bubblewrap, not by vendor/product ID.

---

## Step 5: Play!

1. In Gaming Mode, launch **Factorio Split-Screen**.
   - On launch, the updater checks GitHub for a new release (3-second timeout; starts immediately if offline).
2. In PartyDeck, pick **Factorio Couch Co-op**, assign each controller to a player profile (P1, P2, P3), and start.
3. **Seamless borderless layout:**
   - **2 players:** Top and bottom (`1920x540` each at 100% UI scale on 1080p, or `3840x1080` on 4K).
   - **3 players:** Player 1 on top (`1920x540` at 100% UI scale), Players 2 & 3 on the bottom (`960x540` each at 75% UI scale).
   - Windows have **zero borders and zero titlebars** (PartyDeck KWin `noBorder=true` + Factorio fullscreen inside gamescope). Every launch re-enforces the borderless and UI scale settings automatically, so accidentally toggling display settings in-game cannot break your layout.
4. **Playing together (`couch-coop` mod):**
   - Players 2 & 3 spawn right next to Player 1 with starter items.
   - Use the compact top-left Co-op bar:
     - **Jump:** Teleport next to another player if you get separated.
     - **Cam:** Toggle a small read-only camera window following another player.
     - **Leave:** Saves the world (`_autosave-couch-handover.zip`) and hands hosting over to Player 2 so the others keep playing.
     - **Save & Quit:** Saves the world cleanly before closing all clients (recommended instead of force-closing, since `--host` does not auto-save on window close; regular autosaves also run every 10 minutes).
5. **Continuing next time:** Just launch **Factorio Split-Screen** again — it automatically loads the newest save in `~/factorio-splitscreen/saves/`.

---

## Standalone Factorio fallback (if Steam binary has issues)

By default, the launcher uses your Steam install of Factorio (and PartyDeck's Goldberg isolation keeps each player's username separate). If you ever need the DRM-free standalone Linux build instead:
1. Download the Linux `.tar.xz` from [factorio.com/download](https://www.factorio.com/download) (free for Steam owners after linking your account).
2. Extract it to `~/factorio-splitscreen/factorio/` so `~/factorio-splitscreen/factorio/bin/x64/factorio` exists.
3. The launcher detects it automatically on next launch.

---

## Troubleshooting

- **One controller moves two characters:** Check **Step 3** — Steam Input **must** be set to **Disable Steam Input** for the **Factorio Split-Screen** shortcut.
- **Players 2 or 3 get "Username already taken" or "User verification missing":** Make sure `use_goldberg` is enabled in `partydeck/handler.json` (default), or switch to the standalone Factorio build above.
- **Game feels sluggish with 3 players:** Check **Settings → Display** is set to `1920x1080` (not native 4K), and optionally cap FPS to 30 in the Deck's Quick Access Menu (`...` button → Performance).
- **An update broke something (rollback):** In Desktop Mode Konsole, run:
  ```bash
  ~/factorio-splitscreen/current/launcher/update.sh --rollback
  ```
- **Switch to the `dev` channel for testing:**
  ```bash
  echo dev > ~/factorio-splitscreen/channel
  ```
  (Delete that file to return to stable releases.)

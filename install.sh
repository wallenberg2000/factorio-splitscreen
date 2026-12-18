#!/usr/bin/env bash
# One-line Steam Deck Desktop Mode installer for factorio-splitscreen (#11).
#
# Usage (Konsole in Desktop Mode), public repo:
#   curl -fsSL https://raw.githubusercontent.com/wallenberg2000/factorio-splitscreen/main/install.sh | bash
#
# Private repo: a read-only fine-grained token is needed for the first download *and*
# by bash (which saves it for update.sh). The token is typed hidden, not into history:
#   read -rsp "GitHub token: " T; echo
#   curl -fsSL -H "Authorization: Bearer $T" https://raw.githubusercontent.com/wallenberg2000/factorio-splitscreen/main/install.sh | GITHUB_TOKEN="$T" bash

set -euo pipefail

COUCH_HOME="${COUCH_HOME:-$HOME/factorio-splitscreen}"
GITHUB_REPO="${COUCH_GITHUB_REPO:-wallenberg2000/factorio-splitscreen}"

echo "=== Installing factorio-splitscreen into $COUCH_HOME ==="
mkdir -p "$COUCH_HOME/releases" "$COUCH_HOME/partydeck" "$COUCH_HOME/saves" "$COUCH_HOME/mods" "$COUCH_HOME/players" "$COUCH_HOME/state"

if [[ -n "${GITHUB_TOKEN:-}" ]]; then
    umask 077
    printf '%s\n' "$GITHUB_TOKEN" > "$COUCH_HOME/github-token"
    echo "[install] Saved read-only GitHub token to $COUCH_HOME/github-token"
fi

# Bootstrap update.sh from local repo if run locally, else fetch from GitHub
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || echo "")"
if [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/launcher/update.sh" ]]; then
    LOCAL_VER="$COUCH_HOME/releases/local"
    rm -rf "$LOCAL_VER"
    mkdir -p "$LOCAL_VER"
    cp -r "$SCRIPT_DIR/launcher" "$SCRIPT_DIR/mod" "$SCRIPT_DIR/partydeck" "$SCRIPT_DIR/manifest.json" "$LOCAL_VER/"
    chmod +x "$LOCAL_VER"/launcher/*.sh "$LOCAL_VER"/partydeck/*.sh
    ln -sfn "$LOCAL_VER" "$COUCH_HOME/current"
    "$LOCAL_VER/launcher/update.sh" || true
else
    CURL_AUTH=()
    if [[ -f "$COUCH_HOME/github-token" ]]; then
        CURL_AUTH=(-H "Authorization: Bearer $(tr -d '[:space:]' < "$COUCH_HOME/github-token")")
    fi
    mkdir -p "$COUCH_HOME/launcher"
    curl -fsSL "${CURL_AUTH[@]}" \
        "https://raw.githubusercontent.com/${GITHUB_REPO}/main/launcher/update.sh" \
        -o "$COUCH_HOME/launcher/update.sh"
    chmod +x "$COUCH_HOME/launcher/update.sh"
    "$COUCH_HOME/launcher/update.sh"

    # Pre-release fallback: if no v* GitHub Release has been tagged yet, bootstrap from main tarball
    if [[ ! -L "$COUCH_HOME/current" ]]; then
        echo "[install] No tagged release found yet; bootstrapping from main branch..."
        TMP_DEV="$(mktemp -d)"
        if curl -fsSL "${CURL_AUTH[@]}" \
            "https://api.github.com/repos/${GITHUB_REPO}/tarball/main" \
            -o "$TMP_DEV/main.tar.gz"; then
            BOOT_DIR="$COUCH_HOME/releases/bootstrap"
            rm -rf "$BOOT_DIR"
            mkdir -p "$BOOT_DIR"
            tar -xzf "$TMP_DEV/main.tar.gz" --strip-components=1 -C "$BOOT_DIR"
            chmod +x "$BOOT_DIR"/launcher/*.sh "$BOOT_DIR"/partydeck/*.sh 2>/dev/null || true
            ln -sfn "$BOOT_DIR" "$COUCH_HOME/current"
            "$BOOT_DIR/launcher/update.sh" || true
        fi
        rm -rf "$TMP_DEV"
    fi
fi

# Create Desktop entries so the user can add them to Steam in one click (Add Non-Steam Game)
DESKTOP_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
mkdir -p "$DESKTOP_DIR"

DESKTOP_FILE="$DESKTOP_DIR/factorio-splitscreen.desktop"
cat > "$DESKTOP_FILE" <<EOF
[Desktop Entry]
Name=Factorio Split-Screen
Comment=2-3 player seamless borderless couch co-op Factorio (Continue last world)
Exec=$COUCH_HOME/current/launcher/gaming-mode.sh
Type=Application
Categories=Game;
Terminal=false
EOF
chmod +x "$DESKTOP_FILE"

DESKTOP_NEW_FILE="$DESKTOP_DIR/factorio-splitscreen-new.desktop"
cat > "$DESKTOP_NEW_FILE" <<EOF
[Desktop Entry]
Name=Factorio Split-Screen (New World)
Comment=Start a fresh 2-3 player couch co-op Factorio world (keeps old saves)
Exec=$COUCH_HOME/current/launcher/gaming-mode.sh --new
Type=Application
Categories=Game;
Terminal=false
EOF
chmod +x "$DESKTOP_NEW_FILE"

DESKTOP_TOKEN_FILE="$DESKTOP_DIR/factorio-splitscreen-token.desktop"
cat > "$DESKTOP_TOKEN_FILE" <<EOF2
[Desktop Entry]
Name=Factorio Split-Screen: Enter update token
Comment=Paste the read-only GitHub token once so updates install automatically
Exec=$COUCH_HOME/current/launcher/set-token.sh
Type=Application
Categories=Game;
Terminal=false
EOF2
chmod +x "$DESKTOP_TOKEN_FILE"

# Add the Steam shortcuts (New World split screen, plain Factorio; Steam Input off) so Desktop Mode is never needed again.
# Steam rewrites its files when it exits, so this only works while Steam is closed.
STEAM_DONE=no
if command -v python3 >/dev/null 2>&1; then
    if pgrep -x steam >/dev/null 2>&1; then
        echo "Steam is running: close Steam and run install.sh again to add the Steam shortcuts automatically."
    else
        SC="$COUCH_HOME/current/launcher/steam-shortcut.py"
        # Factorio's own tile starts split screen now; the old plain shortcut is not needed.
        python3 "$SC" --remove "Factorio Split-Screen" \
            && python3 "$SC" "$COUCH_HOME/current/launcher/gaming-mode.sh" --name "Factorio Split-Screen (New World)" --options "--new" \
            && python3 "$SC" "$COUCH_HOME/current/launcher/play-normal.sh" --name "Factorio (Normal)" \
            && python3 "$SC" --factorio-launch-options "$COUCH_HOME/start.sh %command%" \
            && STEAM_DONE=yes
    fi
fi

echo ""
echo "=== Install complete! ==="
if [[ "$STEAM_DONE" == yes ]]; then
    echo "Done. Start Factorio from its normal Steam tile: 1 controller plays normal Factorio,"
    echo "2-3 controllers open split screen. Updates install themselves at launch."
    exit 0
fi
echo "Next (one-time) steps in Desktop Mode:"
echo "  1. Open Steam -> Games -> Add a Non-Steam Game -> pick 'Factorio Split-Screen'"
echo "     (or browse to $COUCH_HOME/current/launcher/gaming-mode.sh)."
echo "  2. In Steam, right-click 'Factorio Split-Screen' -> Properties -> Controller"
echo "     -> set 'Override for Factorio Split-Screen' to 'Disable Steam Input'."
echo "  3. Return to Gaming Mode, dock to your 4K TV, connect 2-3 controllers, and launch!"
echo "     Future updates happen automatically when you start the shortcut."

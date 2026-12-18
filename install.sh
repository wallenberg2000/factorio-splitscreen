#!/usr/bin/env bash
# One-line Steam Deck Desktop Mode installer for factorio-splitscreen (#11).
#
# Usage (Konsole in Desktop Mode):
#   curl -fsSL https://raw.githubusercontent.com/wallenberg2000/factorio-splitscreen/main/install.sh | bash
#
# If the GitHub repo is private, pass a read-only fine-grained token:
#   GITHUB_TOKEN=github_pat_... curl -fsSL ... | bash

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
fi

# Create a Desktop entry so the user can add it to Steam in one click (Add Non-Steam Game)
DESKTOP_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
mkdir -p "$DESKTOP_DIR"
DESKTOP_FILE="$DESKTOP_DIR/factorio-splitscreen.desktop"
cat > "$DESKTOP_FILE" <<EOF
[Desktop Entry]
Name=Factorio Split-Screen
Comment=2-3 player seamless borderless couch co-op Factorio
Exec=$COUCH_HOME/current/launcher/gaming-mode.sh
Type=Application
Categories=Game;
Terminal=false
EOF
chmod +x "$DESKTOP_FILE"

echo ""
echo "=== Install complete! ==="
echo "Next (one-time) steps in Desktop Mode:"
echo "  1. Open Steam -> Games -> Add a Non-Steam Game -> pick 'Factorio Split-Screen'"
echo "     (or browse to $COUCH_HOME/current/launcher/gaming-mode.sh)."
echo "  2. In Steam, right-click 'Factorio Split-Screen' -> Properties -> Controller"
echo "     -> set 'Override for Factorio Split-Screen' to 'Disable Steam Input'."
echo "  3. Return to Gaming Mode, dock to your 4K TV, connect 2-3 controllers, and launch!"
echo "     Future updates happen automatically when you start the shortcut."

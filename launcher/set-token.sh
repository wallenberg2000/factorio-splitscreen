#!/usr/bin/env bash
# Click-only way to give the Deck its read-only GitHub token (for automatic updates
# while the repo is private). Started from the "Factorio Split-Screen: Enter update
# token" app entry in Desktop Mode: paste the token into the dialog, press OK.
# The token is checked against GitHub before it is saved; nothing is typed in a terminal.

set -uo pipefail

COUCH_HOME="${COUCH_HOME:-$HOME/factorio-splitscreen}"
GITHUB_REPO="${COUCH_GITHUB_REPO:-wallenberg2000/factorio-splitscreen}"
TOKEN_FILE="$COUCH_HOME/github-token"
TITLE="Factorio Split-Screen"

ask()  { kdialog --title "$TITLE" --password "$1" 2>/dev/null || zenity --password --title "$TITLE" 2>/dev/null; }
info() { kdialog --title "$TITLE" --msgbox "$1" 2>/dev/null || zenity --info --title "$TITLE" --text "$1" 2>/dev/null || echo "$1"; }
fail() { kdialog --title "$TITLE" --error "$1" 2>/dev/null || zenity --error --title "$TITLE" --text "$1" 2>/dev/null || echo "$1" >&2; }

token="$(ask "Paste the read-only GitHub token (github_pat_...) and press OK:")" || exit 0
token="$(printf '%s' "$token" | tr -d '[:space:]')"
[[ -n "$token" ]] || exit 0

code="$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 10 --retry 2 --max-time 20 \
    -H "Authorization: Bearer $token" "https://api.github.com/repos/${GITHUB_REPO}" 2>/dev/null || echo 000)"
if [[ "$code" != "200" ]]; then
    fail "GitHub did not accept this token for ${GITHUB_REPO} (HTTP $code).
Check that it has access to this repository with Contents: Read-only, and that it was copied completely.
Nothing was saved."
    exit 1
fi

mkdir -p "$COUCH_HOME"
( umask 077; printf '%s\n' "$token" > "$TOKEN_FILE" )
out="$("$COUCH_HOME/current/launcher/update.sh" 2>&1 | tail -n 3)"
info "Token saved. Automatic updates are on.

$out"

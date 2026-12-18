#!/usr/bin/env bash
# Self-updater for factorio-splitscreen on Steam Deck (#11).
# Uses only curl, tar, sha256sum (standard on SteamOS, no root, all inside ~/factorio-splitscreen/).
# Offline or any error: exits 0 cleanly so the existing installed version still launches.

set -euo pipefail

COUCH_HOME="${COUCH_HOME:-$HOME/factorio-splitscreen}"
GITHUB_REPO="${COUCH_GITHUB_REPO:-wallenberg2000/factorio-splitscreen}"
RELEASES_DIR="$COUCH_HOME/releases"
PARTYDECK_DIR="$COUCH_HOME/partydeck"
CURRENT_LINK="$COUCH_HOME/current"
PREV_LINK="$COUCH_HOME/previous"
TOKEN_FILE="$COUCH_HOME/github-token"
CHANNEL_FILE="$COUCH_HOME/channel"

mkdir -p "$RELEASES_DIR" "$PARTYDECK_DIR"

# Fixed entry point for Factorio's own Steam tile (launch options: "<this>/start.sh %command%").
# It lives outside releases/ so it never changes with an update, and starts normal Factorio
# when the current release has no entry script.
START_SH="$COUCH_HOME/start.sh"
if [[ ! -x "$START_SH" ]] || ! grep -q "factorio-entry.sh" "$START_SH" 2>/dev/null; then
    cat > "$START_SH" <<'EOS'
#!/usr/bin/env bash
# Factorio's Steam launch options run this: <path>/start.sh %command%
E="$(dirname "$(readlink -f "$0")")/current/launcher/factorio-entry.sh"
[[ -x "$E" ]] && exec "$E" "$@"
exec "$@"
EOS
    chmod +x "$START_SH"
fi

CHANNEL="release"
if [[ -f "$CHANNEL_FILE" ]]; then
    CHANNEL="$(tr -d '[:space:]' < "$CHANNEL_FILE")"
fi

CURL_AUTH=()
if [[ -f "$TOKEN_FILE" ]]; then
    TOKEN="$(tr -d '[:space:]' < "$TOKEN_FILE")"
    [[ -n "$TOKEN" ]] && CURL_AUTH=(-H "Authorization: Bearer $TOKEN")
fi

log() { echo "[update] $*"; }

# API URL of a release asset, by file name. Private repos only serve assets through
# the API (/releases/assets/<id> with "Accept: application/octet-stream"); the
# browser_download_url refuses tokens. Works for public repos too. Pure tr + awk,
# no jq: splitting on , { } puts every JSON field on its own line, and GitHub lists an
# asset's "url" before its "name".
asset_api_url() {
    local json="$1" want="$2"
    printf '%s' "$json" | tr ',{}' '\n\n\n' | awk -v want="$want" '
        /"url"[[:space:]]*:[[:space:]]*"https:\/\/api\.github\.com\/repos\/[^"]*\/releases\/assets\/[0-9]+"/ {
            match($0, /https:[^"]+/); u = substr($0, RSTART, RLENGTH)
        }
        /"name"[[:space:]]*:/ {
            if (index($0, "\"" want "\"") && u != "") { print u; exit }
        }'
}

download_asset() { # api_url output_file max_seconds
    curl -fsSL --connect-timeout 10 --retry 2 --retry-delay 1 --max-time "$3" "${CURL_AUTH[@]}" \
        -H "Accept: application/octet-stream" -o "$2" "$1"
}

# Rollback helper: `./update.sh --rollback`
if [[ "${1:-}" == "--rollback" ]]; then
    if [[ -L "$PREV_LINK" ]]; then
        prev_target="$(readlink "$PREV_LINK")"
        ln -sfn "$prev_target" "$CURRENT_LINK"
        log "Rolled back current -> $prev_target"
        exit 0
    else
        log "No previous version available for rollback."
        exit 1
    fi
fi

# Fetch the pinned PartyDeck SteamOS package if missing or the version changed.
# The SteamOS package (not the AppImage) has GamingModeLauncher.sh, which starts
# PartyDeck with its own KWin session in Gaming Mode; it runs ./partydeck, so it must
# be started from inside $PARTYDECK_DIR (gaming-mode.sh does that).
ensure_partydeck() {
    local manifest="$1"
    [[ -f "$manifest" ]] || return 0
    local wanted
    wanted="$(sed -n 's/.*"partydeck_version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$manifest" | head -n1)"
    [[ -n "$wanted" ]] || return 0

    local ver_file="$PARTYDECK_DIR/.version"
    local installed=""
    [[ -f "$ver_file" ]] && installed="$(tr -d '[:space:]' < "$ver_file")"
    if [[ "$installed" == "$wanted" && -x "$PARTYDECK_DIR/GamingModeLauncher.sh" ]]; then
        return 0
    fi

    log "Checking PartyDeck $wanted..."
    local pd_json
    pd_json="$(curl -fsSL --connect-timeout 10 --retry 2 --retry-delay 1 --max-time 15 \
        "https://api.github.com/repos/partydeck/partydeck/releases/tags/${wanted}" 2>/dev/null || true)"
    [[ -n "$pd_json" ]] || { log "Offline or PartyDeck release unavailable; keeping existing."; return 0; }

    local url
    url="$(printf '%s' "$pd_json" | grep -oE 'https://[^"]+-SteamOS-x86_64\.tar\.gz' | head -n1 || true)"
    [[ -n "$url" ]] || { log "No SteamOS package found in PartyDeck $wanted."; return 0; }

    local tmp
    tmp="$(mktemp -d)"
    if curl -fsSL --connect-timeout 10 --retry 2 --retry-delay 1 --max-time 300 -o "$tmp/partydeck.tar.gz" "$url" \
        && mkdir -p "$tmp/new" && tar -xzf "$tmp/partydeck.tar.gz" -C "$tmp/new" \
        && [[ -x "$tmp/new/GamingModeLauncher.sh" && -x "$tmp/new/partydeck" ]]; then
        rm -rf "$PARTYDECK_DIR.old"
        [[ -d "$PARTYDECK_DIR" ]] && mv "$PARTYDECK_DIR" "$PARTYDECK_DIR.old"
        mv "$tmp/new" "$PARTYDECK_DIR"
        printf '%s\n' "$wanted" > "$ver_file"
        rm -rf "$PARTYDECK_DIR.old"
        log "Installed PartyDeck $wanted."
    else
        log "PartyDeck download failed; keeping existing."
    fi
    rm -rf "$tmp"
}

install_from_dev() {
    local tmp_dir
    tmp_dir="$(mktemp -d)"
    trap 'rm -rf "$tmp_dir"' RETURN

    local tar_url="https://api.github.com/repos/${GITHUB_REPO}/tarball/main"
    if ! curl -fsSL --connect-timeout 10 --retry 2 --retry-delay 1 --max-time 60 "${CURL_AUTH[@]}" -o "$tmp_dir/dev.tar.gz" "$tar_url"; then
        log "Dev channel fetch failed or offline; using installed version."
        return 0
    fi

    local target="$RELEASES_DIR/dev-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$target"
    tar -xzf "$tmp_dir/dev.tar.gz" --strip-components=1 -C "$target"
    chmod +x "$target"/launcher/*.sh "$target"/partydeck/*.sh 2>/dev/null || true

    if [[ -L "$CURRENT_LINK" ]]; then
        ln -sfn "$(readlink "$CURRENT_LINK")" "$PREV_LINK"
    fi
    ln -sfn "$target" "$CURRENT_LINK"
    log "Updated to dev snapshot: $target"

    # Prune old dev-* folders, keeping only the newest 2 (current + previous for rollback)
    local old_devs
    old_devs="$(ls -1dt "$RELEASES_DIR"/dev-* 2>/dev/null | tail -n +3 || true)"
    if [[ -n "$old_devs" ]]; then
        while IFS= read -r d; do
            [[ -n "$d" ]] && rm -rf "$d"
        done <<< "$old_devs"
    fi

    ensure_partydeck "$target/manifest.json"
}

if [[ "$CHANNEL" == "dev" ]]; then
    install_from_dev
    exit 0
fi

# Release channel: check (10 s connect, 2 retries) for latest GitHub release
RELEASE_JSON="$(curl -fsSL --connect-timeout 10 --retry 2 --retry-delay 1 --max-time 15 "${CURL_AUTH[@]}" \
    "https://api.github.com/repos/${GITHUB_REPO}/releases/latest" 2>/dev/null || true)"

if [[ -z "$RELEASE_JSON" ]]; then
    log "Offline, GitHub unreachable, or no access to the repo; starting installed version."
    ensure_partydeck "$CURRENT_LINK/manifest.json"  # PartyDeck is public: still fetch it
    exit 0
fi

TAG="$(printf '%s' "$RELEASE_JSON" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)"
if [[ -z "$TAG" ]]; then
    log "No release tag found; starting installed version."
    ensure_partydeck "$CURRENT_LINK/manifest.json"
    exit 0
fi

TARGET_DIR="$RELEASES_DIR/$TAG"
if [[ -L "$CURRENT_LINK" && "$(readlink "$CURRENT_LINK")" == "$TARGET_DIR" ]]; then
    ensure_partydeck "$TARGET_DIR/manifest.json"
    exit 0
fi

ARCHIVE_NAME="factorio-splitscreen-${TAG}.tar.gz"
ARCHIVE_URL="$(asset_api_url "$RELEASE_JSON" "$ARCHIVE_NAME" || true)"
SHA_URL="$(asset_api_url "$RELEASE_JSON" "${ARCHIVE_NAME}.sha256" || true)"

if [[ -z "$ARCHIVE_URL" || -z "$SHA_URL" ]]; then
    log "Release $TAG missing tarball or checksum; starting installed version."
    exit 0
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

log "Downloading $TAG..."
if ! download_asset "$ARCHIVE_URL" "$TMP_DIR/$ARCHIVE_NAME" 60; then
    log "Download failed; starting installed version."
    exit 0
fi
if ! download_asset "$SHA_URL" "$TMP_DIR/${ARCHIVE_NAME}.sha256" 30; then
    log "Checksum download failed; starting installed version."
    exit 0
fi

if ! (cd "$TMP_DIR" && sha256sum -c "${ARCHIVE_NAME}.sha256" >/dev/null 2>&1); then
    log "ERROR: Checksum verification failed for $TAG! Keeping installed version."
    exit 0
fi

mkdir -p "$TARGET_DIR"
tar -xzf "$TMP_DIR/$ARCHIVE_NAME" -C "$TARGET_DIR"
chmod +x "$TARGET_DIR"/launcher/*.sh "$TARGET_DIR"/partydeck/*.sh 2>/dev/null || true

if [[ -L "$CURRENT_LINK" ]]; then
    ln -sfn "$(readlink "$CURRENT_LINK")" "$PREV_LINK"
fi
ln -sfn "$TARGET_DIR" "$CURRENT_LINK"
log "Updated to $TAG."

ensure_partydeck "$TARGET_DIR/manifest.json"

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

# Fetch pinned PartyDeck AppImage if missing or version changed
ensure_partydeck() {
    local manifest="$1"
    [[ -f "$manifest" ]] || return 0
    local wanted
    wanted="$(sed -n 's/.*"partydeck_version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$manifest" | head -n1)"
    [[ -n "$wanted" ]] || return 0

    local ver_file="$PARTYDECK_DIR/.version"
    local installed=""
    [[ -f "$ver_file" ]] && installed="$(tr -d '[:space:]' < "$ver_file")"
    if [[ "$installed" == "$wanted" && -x "$PARTYDECK_DIR/PartyDeck.AppImage" ]]; then
        return 0
    fi

    log "Checking PartyDeck $wanted..."
    local pd_json
    pd_json="$(curl -fsSL --connect-timeout 3 --max-time 5 \
        "https://api.github.com/repos/partydeck/partydeck/releases/tags/${wanted}" 2>/dev/null || true)"
    [[ -n "$pd_json" ]] || { log "Offline or PartyDeck release unavailable; keeping existing."; return 0; }

    local url
    url="$(printf '%s' "$pd_json" | grep -oE 'https://[^"]+\.AppImage' | head -n1 || true)"
    [[ -n "$url" ]] || { log "No AppImage asset found in PartyDeck $wanted."; return 0; }

    local tmp_app="$PARTYDECK_DIR/PartyDeck.AppImage.tmp"
    if curl -fsSL --connect-timeout 5 --max-time 120 -o "$tmp_app" "$url"; then
        chmod +x "$tmp_app"
        mv "$tmp_app" "$PARTYDECK_DIR/PartyDeck.AppImage"
        printf '%s\n' "$wanted" > "$ver_file"
        log "Installed PartyDeck $wanted."
    else
        rm -f "$tmp_app"
        log "PartyDeck download failed; keeping existing."
    fi
}

install_from_dev() {
    local tmp_dir
    tmp_dir="$(mktemp -d)"
    trap 'rm -rf "$tmp_dir"' RETURN

    local tar_url="https://api.github.com/repos/${GITHUB_REPO}/tarball/main"
    if ! curl -fsSL --connect-timeout 3 --max-time 20 "${CURL_AUTH[@]}" -o "$tmp_dir/dev.tar.gz" "$tar_url"; then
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

# Release channel: 3-second timeout check for latest GitHub release
RELEASE_JSON="$(curl -fsSL --connect-timeout 3 --max-time 3 "${CURL_AUTH[@]}" \
    "https://api.github.com/repos/${GITHUB_REPO}/releases/latest" 2>/dev/null || true)"

if [[ -z "$RELEASE_JSON" ]]; then
    log "Offline or GitHub unreachable (3s timeout); starting installed version."
    exit 0
fi

TAG="$(printf '%s' "$RELEASE_JSON" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)"
if [[ -z "$TAG" ]]; then
    log "No release tag found; starting installed version."
    exit 0
fi

TARGET_DIR="$RELEASES_DIR/$TAG"
if [[ -L "$CURRENT_LINK" && "$(readlink "$CURRENT_LINK")" == "$TARGET_DIR" ]]; then
    ensure_partydeck "$TARGET_DIR/manifest.json"
    exit 0
fi

ARCHIVE_NAME="factorio-splitscreen-${TAG}.tar.gz"
ARCHIVE_URL="$(printf '%s' "$RELEASE_JSON" | grep -oE "https://[^\"]+/${ARCHIVE_NAME}" | head -n1 || true)"
SHA_URL="$(printf '%s' "$RELEASE_JSON" | grep -oE "https://[^\"]+/${ARCHIVE_NAME}\.sha256" | head -n1 || true)"

if [[ -z "$ARCHIVE_URL" || -z "$SHA_URL" ]]; then
    log "Release $TAG missing tarball or checksum; starting installed version."
    exit 0
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

log "Downloading $TAG..."
if ! curl -fsSL --connect-timeout 3 --max-time 30 "${CURL_AUTH[@]}" -o "$TMP_DIR/$ARCHIVE_NAME" "$ARCHIVE_URL"; then
    log "Download failed; starting installed version."
    exit 0
fi
if ! curl -fsSL --connect-timeout 3 --max-time 10 "${CURL_AUTH[@]}" -o "$TMP_DIR/${ARCHIVE_NAME}.sha256" "$SHA_URL"; then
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

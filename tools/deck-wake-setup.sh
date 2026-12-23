#!/usr/bin/env bash
# Runs on the Deck as root (tools/wake-deck.ps1 -Setup does that): let the home Wi-Fi wake the
# Deck from sleep (#30), but only when it goes to sleep on the charger or dock, to save battery.
# SteamOS keeps /etc/systemd/system/*.service and *.wants across its updates.
# Undo: sudo systemctl disable --now deck-wake.service
set -euo pipefail
UNIT=/etc/systemd/system/deck-wake.service

on_power() { grep -qx 1 /sys/class/power_supply/ACAD/online; }

on_power || { echo "Put the Deck on its dock or charger first, then run this again."; exit 1; }
iw phy phy0 info | grep -q "wake up on magic packet" || { echo "This Wi-Fi chip cannot do it."; exit 1; }

cat > "$UNIT" <<'UNITEND'
[Unit]
Description=Wake over Wi-Fi from sleep, only when on power
Before=sleep.target

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'if grep -qx 1 /sys/class/power_supply/ACAD/online; then iw phy phy0 wowlan enable magic-packet; else iw phy phy0 wowlan disable; fi; iw phy phy0 wowlan show'

[Install]
WantedBy=sleep.target
UNITEND
systemctl daemon-reload
systemctl enable --quiet deck-wake.service

echo "Wake-up over Wi-Fi is on. The Deck now goes to sleep for the test."
# It wakes by itself after 4 minutes if the signal does not work.
systemd-run --quiet --collect --on-active=10 /bin/sh -c 'rtcwake -m no -s 240 && systemctl suspend'

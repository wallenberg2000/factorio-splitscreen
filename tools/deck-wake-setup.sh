#!/usr/bin/env bash
# Runs on the Deck as root (tools/wake-deck.ps1 -Setup does that): let the network cable in the
# dock wake the Deck from sleep (#30). Away from the dock nothing listens, so no battery is used.
# Also switches Wi-Fi wake-up off: with it on, the Deck froze during a night asleep.
# Exit code 3: Wi-Fi wake-up is off, but there is no cable to use.
set -euo pipefail

while IFS=: read -r uuid type; do
  [ "$type" = 802-11-wireless ] || continue
  nmcli connection modify "$uuid" 802-11-wireless.wake-on-wlan default
done < <(nmcli -t -f UUID,TYPE connection show)
iw phy phy0 wowlan disable || true
if [ -e /etc/systemd/system/deck-wake.service ]; then
  systemctl disable --quiet deck-wake.service
  rm /etc/systemd/system/deck-wake.service
  systemctl daemon-reload
fi
echo "Wake-up over Wi-Fi is off."

cable="$(nmcli -t -f UUID,TYPE connection show --active | sed -n 's/:802-3-ethernet$//p' | head -n 1)"
if [ -z "$cable" ]; then
  echo "No network cable found in the dock. Plug one in and run this again to use and test it."
  exit 3
fi
nmcli connection modify "$cable" 802-3-ethernet.wake-on-lan magic
nmcli connection up "$cable" >/dev/null
echo "Wake-up over the cable is on. The Deck now goes to sleep for the test."
# It wakes by itself after 4 minutes if the signal does not work.
systemd-run --quiet --collect --on-active=10 /bin/sh -c 'rtcwake -m no -s 240 && systemctl suspend'

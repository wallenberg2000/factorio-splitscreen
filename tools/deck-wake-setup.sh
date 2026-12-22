#!/usr/bin/env bash
# Runs on the Deck as root (tools/wake-deck.ps1 -Setup does that): let the current Wi-Fi network
# wake the Deck from sleep (#30). NetworkManager keeps the setting across SteamOS updates.
# Undo: sudo nmcli connection modify "<network>" 802-11-wireless.wake-on-wlan default
set -euo pipefail
LOG=/home/deck/deck-wake.log

if [ "${1:-}" = "--test" ]; then
  # Started in the background, because reconnecting the Wi-Fi ends the SSH connection.
  exec >"$LOG" 2>&1
  nmcli connection up "$2"
  sleep 12
  iw phy phy0 wowlan show
  rtcwake -m no -s 240   # wakes by itself after 4 minutes if the signal does not work
  date '+asleep %T'
  systemctl suspend
  exit
fi

con="$(nmcli -t -f NAME,TYPE connection show --active | sed -n 's/:802-11-wireless$//p' | head -n 1)"
[ -n "$con" ] || { echo "The Deck is not on Wi-Fi."; exit 1; }
nmcli connection modify "$con" 802-11-wireless.wake-on-wlan magic
echo "Wake-up over Wi-Fi is on for this network. The Deck now goes to sleep for the test."
systemd-run --quiet --collect --on-active=3 bash "$(readlink -f "$0")" --test "$con"

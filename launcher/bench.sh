#!/usr/bin/env bash
# Hardware benchmark helper for Steam Deck (#6).
# Measures total RSS RAM and CPU% of all running Factorio processes for 2 or 3 players.
#
# Usage: ./bench.sh [--players 2|3] [--mode host|headless] [--duration 60]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLAYERS=2
MODE="host"
DURATION=60

while [[ $# -gt 0 ]]; do
    case "$1" in
        --players)  PLAYERS="$2"; shift 2 ;;
        --mode)     MODE="$2"; shift 2 ;;
        --duration) DURATION="$2"; shift 2 ;;
        *) echo "Unknown arg: $1" >&2; exit 1 ;;
    esac
done

echo "=== Factorio Split-Screen Deck Benchmark (players=$PLAYERS, mode=$MODE, duration=${DURATION}s) ==="
"$SCRIPT_DIR/launch.sh" --players "$PLAYERS" --mode "$MODE" &
LAUNCH_PID=$!

trap 'kill "$LAUNCH_PID" 2>/dev/null || true' EXIT INT TERM

sleep 15
echo "timestamp,procs,rss_mb,cpu_pct"
for (( s=0; s<DURATION; s+=2 )); do
    stats="$(ps -C factorio -o rss=,pcpu= 2>/dev/null | awk '{n++; rss+=$1; cpu+=$2} END {printf "%d,%.1f,%.1f", n+0, rss/1024, cpu+0}')"
    printf '%s,%s\n' "$(date +%H:%M:%S)" "${stats:-0,0.0,0.0}"
    sleep 2
done

kill "$LAUNCH_PID" 2>/dev/null || true
wait "$LAUNCH_PID" 2>/dev/null || true
echo "=== Benchmark complete ==="

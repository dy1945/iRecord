#!/bin/bash
# Prints what iRecord uses while idle in the menu bar and while recording the
# main display at 60 fps. Usage: scripts/measure_resources.sh path/to/iRecord
set -euo pipefail
APP="$1"

cpu_seconds() { ps -o cputime= -p "$1" | awk -F: '{ s = 0; for (i = 1; i <= NF; i++) s = s * 60 + $i; print s }'; }

"$APP" > /dev/null 2>&1 &
PID=$!
trap 'kill $PID 2>/dev/null || true' EXIT
sleep 10                                  # let launching settle
BEFORE=$(cpu_seconds $PID)
sleep 20
AFTER=$(cpu_seconds $PID)
echo "[resources] idle: $(echo "$BEFORE $AFTER" | awk '{ printf "%.2f", ($2 - $1) / 20 * 100 }')% CPU, $(ps -o rss= -p $PID | awk '{ printf "%.0f", $1 / 1024 }') MB"
kill $PID; wait $PID 2>/dev/null || true
trap - EXIT

LOG=$(mktemp)
/usr/bin/time -l "$APP" --selftest 10 60 > "$LOG" 2>&1 || { cat "$LOG"; exit 1; }
awk '/ real / { cpu = ($3 + $5) / $1 * 100 }
     /peak memory footprint/ { mem = $1 / 1048576 }
     END { printf "[resources] recording 60 fps: %.0f%% of one core, peak %.0f MB\n", cpu, mem }' "$LOG"

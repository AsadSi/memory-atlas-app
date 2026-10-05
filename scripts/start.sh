#!/bin/sh
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OPEN_BROWSER=1
if [ "${1:-}" = "--no-open" ]; then OPEN_BROWSER=0; fi
PID_FILE="$HOME/Documents/Memory Atlas/memory-atlas.pid"
mkdir -p "$HOME/Documents/Memory Atlas"
# A PID file only counts if that process is still our server; PIDs get reused.
if [ -f "$PID_FILE" ] && ps -p "$(cat "$PID_FILE")" -o command= 2>/dev/null | grep -q "atlas.py serve"; then
  if [ "$OPEN_BROWSER" -eq 1 ]; then open "http://127.0.0.1:8764"; fi
  exit 0
fi
cd "$DIR"
nohup python3 "$DIR/atlas.py" serve >> "$HOME/Documents/Memory Atlas/server.log" 2>&1 &
echo $! > "$PID_FILE"
for _ in $(seq 1 40); do
  if ! kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
    rm -f "$PID_FILE"
    echo "Memory Atlas could not start; see ~/Documents/Memory Atlas/server.log" >&2
    exit 1
  fi
  if curl -fsS "http://127.0.0.1:8764/api/stats" >/dev/null 2>&1; then
    if [ "$OPEN_BROWSER" -eq 1 ]; then open "http://127.0.0.1:8764"; fi
    exit 0
  fi
  sleep 0.15
done
kill "$(cat "$PID_FILE")" 2>/dev/null || true
rm -f "$PID_FILE"
echo "Memory Atlas did not start; see ~/Documents/Memory Atlas/server.log" >&2
exit 1

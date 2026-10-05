#!/bin/sh
set -eu
PID_FILE="$HOME/Documents/Memory Atlas/memory-atlas.pid"
if [ ! -f "$PID_FILE" ]; then echo "Memory Atlas is not running."; exit 0; fi
PID=$(cat "$PID_FILE")
# Only signal the PID if it is still our server; PIDs get reused.
if ps -p "$PID" -o command= 2>/dev/null | grep -q "atlas.py serve"; then kill "$PID"; fi
rm -f "$PID_FILE"
echo "Memory Atlas stopped."

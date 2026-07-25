#!/usr/bin/env sh
# GPU Cluster Dashboard - client launcher (Linux / macOS)
#
# Usage:  ./start.sh [config-file]     (default: config.json)
#         ./start.sh --demo            fake data, no cluster needed
set -e
cd "$(dirname "$0")"

if ! command -v node >/dev/null 2>&1; then
  echo "[ERROR] Node.js not found. Install it from https://nodejs.org/ (v18 or newer)."
  exit 1
fi

if [ "$1" = "--demo" ]; then
  exec node agent.js --demo
fi

CFG="${1:-config.json}"
if [ ! -f "$CFG" ]; then
  echo "[ERROR] $CFG not found."
  echo "        Copy the example and edit it:  cp config.example.json config.json"
  echo "        Or preview with fake data:     ./start.sh --demo"
  exit 1
fi

exec node agent.js "$CFG"

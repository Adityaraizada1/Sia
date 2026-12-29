#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"$ROOT_DIR/scripts/build-app.sh"

echo "Stopping any running Sia & voice engine instances..."
pkill -f "/Applications/Sia.app/Contents/MacOS/Sia" 2>/dev/null || true
pkill -f "voice-engine/server.py" 2>/dev/null || true
sleep 0.6

echo "Installing Sia.app into /Applications..."
rm -rf /Applications/Sia.app
cp -R "$ROOT_DIR/build/Sia.app" /Applications/Sia.app
codesign --force --deep --sign - /Applications/Sia.app >/dev/null 2>&1 || true

echo "Launching /Applications/Sia.app..."
open -a /Applications/Sia.app

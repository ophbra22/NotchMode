#!/bin/bash
# Builds NotchMode and installs it to ~/Applications/NotchMode.app
set -euo pipefail
cd "$(dirname "$0")"

if [[ "${1:-}" == "--probe" && -s diag.sh ]]; then bash diag.sh; exit 0; fi

APP="$HOME/Applications/NotchMode.app"
mkdir -p build

if ! xcode-select -p >/dev/null 2>&1; then
  echo "▸ Need Apple's developer tools (one-time). A window will open – click Install, then run this again."
  xcode-select --install || true
  exit 1
fi

echo "▸ Compiling…"
xcrun swiftc -O -swift-version 5 -parse-as-library \
  -target "$(uname -m)-apple-macos14.0" \
  Sources/*.swift -o build/NotchMode

if [[ "${1:-}" == "--probe" ]]; then
  ./build/NotchMode --probe
  exit 0
fi

echo "▸ Installing to $APP"
pkill -x NotchMode 2>/dev/null || true
sleep 0.5
mkdir -p "$APP/Contents/MacOS"
cp build/NotchMode "$APP/Contents/MacOS/NotchMode"
cp Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp -R Resources/. "$APP/Contents/Resources/" 2>/dev/null || true
codesign --force --sign - "$APP" >/dev/null 2>&1 || true

open "$APP"
echo "✓ NotchMode is running"

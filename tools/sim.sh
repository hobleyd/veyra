#!/bin/sh
# Builds Veyra for the simulator and runs it on the booted (or first available) iPhone simulator.
#
#   tools/sim.sh
set -e
cd "$(dirname "$0")/.."
booted=$(xcrun simctl list devices booted | grep -Eo '[0-9A-F-]{36}' | head -1)
if [ -z "$booted" ]; then
  booted=$(xcrun simctl list devices available | grep -E 'iPhone' | grep -Eo '[0-9A-F-]{36}' | head -1)
  [ -n "$booted" ] || { echo "No iPhone simulator; install one with: xcodebuild -downloadPlatform iOS" >&2; exit 1; }
  xcrun simctl boot "$booted"
fi
xcodegen generate --quiet
xcodebuild build -project Veyra.xcodeproj -scheme Veyra -configuration Debug \
  -destination "id=$booted" -derivedDataPath build/sim -quiet
xcrun simctl install "$booted" build/sim/Build/Products/Debug-iphonesimulator/Veyra.app
xcrun simctl launch "$booted" au.com.sharpblue.veyra

#!/bin/sh
# Builds Veyra for the simulator and runs it on the booted (or first available) iPhone simulator.
#
#   tools/sim.sh                         # your real server, as set in Settings
#   tools/sim.sh mock                    # tools/mock_airsonic.py (start it first), syncing a
#                                        # playlist, an album and the 80s smart list
#
# Simulator builds are signed with the CarPlay entitlement (the simulator doesn't check
# provisioning profiles), so Simulator → I/O → External Displays → CarPlay shows Veyra.
set -e
cd "$(dirname "$0")/.."
booted=$(xcrun simctl list devices booted | grep -Eo '[0-9A-F-]{36}' | head -1)
if [ -z "$booted" ]; then
  booted=$(xcrun simctl list devices available | grep -E 'iPhone' | grep -Eo '[0-9A-F-]{36}' | head -1)
  [ -n "$booted" ] || { echo "No iPhone simulator; install one with: xcodebuild -downloadPlatform iOS" >&2; exit 1; }
  xcrun simctl boot "$booted"
fi
open -a Simulator
xcodegen generate --quiet
xcodebuild build -project Veyra.xcodeproj -scheme Veyra -configuration Debug \
  -destination "id=$booted" -derivedDataPath build/sim VEYRA_ENTITLEMENTS=VeyraCarPlay -quiet
xcrun simctl install "$booted" build/sim/Build/Products/Debug-iphonesimulator/Veyra.app
xcrun simctl terminate "$booted" au.com.sharpblue.veyra 2>/dev/null || true
if [ "$1" = mock ]; then
  SIMCTL_CHILD_VEYRA_DEBUG_SERVER=http://127.0.0.1:4041 \
  SIMCTL_CHILD_VEYRA_DEBUG_SYNC="playlist:p1,album:al1,smart:3" \
    xcrun simctl launch "$booted" au.com.sharpblue.veyra
else
  xcrun simctl launch "$booted" au.com.sharpblue.veyra
fi

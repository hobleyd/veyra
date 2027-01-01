#!/bin/sh
# Builds Veyra (Release, optimised) and installs it on your iPhone.
#
#   tools/ios-device.sh [name or UDID]
#
# With no argument it uses the one paired iPhone or iPad. A name is matched
# only against iOS devices, since a paired Apple Watch usually has the same
# name as its phone.
#
# Installs with `xcrun devicectl`, which installs over the top and keeps the
# app's data (the synced music, the database, the queue). Never uninstall
# first: that deletes every downloaded song.
#
# Signs with automatic development signing, with the CarPlay audio
# entitlement. VEYRA_ENTITLEMENTS=Veyra builds without CarPlay. The team is
# passed on the command line, not left to project.yml, because Swift package
# targets (the Google Cast SDK's resource bundles) don't inherit the project's
# DEVELOPMENT_TEAM and fail to sign without one.
set -e
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

xcrun devicectl list devices --quiet --json-output "$work/devices.json" >/dev/null
i=0
udid=
while plutil -extract result.devices.$i json -o /dev/null "$work/devices.json" 2>/dev/null; do
  get() { plutil -extract "result.devices.$i.$1" raw "$work/devices.json" 2>/dev/null; }
  if [ "$(get hardwareProperties.platform)" = iOS ] && [ "$(get hardwareProperties.reality)" = physical ]; then
    name=$(get deviceProperties.name)
    this=$(get hardwareProperties.udid)
    if [ -z "$1" ] || [ "$1" = "$name" ] || [ "$1" = "$this" ]; then
      if [ -n "$udid" ]; then
        echo "More than one device matches${1:+ \"$1\"}; give its UDID (xcrun devicectl list devices)." >&2
        exit 1
      fi
      udid=$this
    fi
  fi
  i=$((i + 1))
done
if [ -z "$udid" ]; then
  echo "No paired iPhone or iPad${1:+ called \"$1\"}." >&2
  exit 1
fi

team=$(sed -n 's/^ *DEVELOPMENT_TEAM: *//p' project.yml | head -n 1)
if [ -z "$team" ]; then
  echo "No DEVELOPMENT_TEAM in project.yml." >&2
  exit 1
fi

xcodegen generate --quiet
xcodebuild build \
  -project Veyra.xcodeproj -scheme Veyra -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build/device \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
  CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" PROVISIONING_PROFILE_SPECIFIER= \
  DEVELOPMENT_TEAM="$team" \
  VEYRA_ENTITLEMENTS="${VEYRA_ENTITLEMENTS:-VeyraCarPlay}" \
  -quiet

xcrun devicectl device install app --device "$udid" build/device/Build/Products/Release-iphoneos/Veyra.app
echo "Installed on $udid."

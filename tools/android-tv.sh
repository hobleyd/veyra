#!/usr/bin/env bash
# Builds Veyra for Android TV and installs it over Wi-Fi.
#
#   tools/android-tv.sh <TV's IP address>[:port]
#   tools/android-tv.sh              the one TV already connected to adb
#
# First, on the TV: Settings → System → About → press OK on "Android TV OS
# build" seven times, then System → Developer options → turn on USB debugging
# (and wireless debugging, if it's listed). Say yes when the TV asks.
#
# Installs over the old version and keeps its data. Never uninstall first:
# that deletes every synced song. Updates must come from the same computer, as
# its debug key signs them.
set -euo pipefail
cd "$(dirname "$0")/../android"
export ANDROID_HOME=${ANDROID_HOME:-$([ -d "$HOME/Library/Android/sdk" ] && echo "$HOME/Library/Android/sdk" || echo "$HOME/Android/Sdk")}
for studio in "/Applications/Android Studio.app/Contents/jbr/Contents/Home" /opt/android-studio/jbr; do
  if [ -z "${JAVA_HOME:-}" ] && [ -d "$studio" ]; then export JAVA_HOME=$studio; fi
done
adb=$ANDROID_HOME/platform-tools/adb
where=()
if [ $# -gt 0 ]; then
  tv=$1; [[ $tv == *:* ]] || tv=$tv:5555
  "$adb" connect "$tv"
  where=(-s "$tv")
fi
"$adb" ${where[@]+"${where[@]}"} get-state >/dev/null
./gradlew --console=plain -q :app:assembleRelease
"$adb" ${where[@]+"${where[@]}"} install -r app/build/outputs/apk/release/app-release.apk
"$adb" ${where[@]+"${where[@]}"} shell am start -n au.com.sharpblue.veyra.tv/.MainActivity

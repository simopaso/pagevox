#!/bin/bash
# Pictures of the app in a simulated iPhone Duo, taken on GitHub's Mac: there is no
# Mac here to look at a layout on. Both of its screens, in dark and light,
# on a page that follows the phone's setting (the manual) and one that is
# always light (a plain Wikipedia article).
#   pictures.sh <Closed|Open> <folder for the pictures>
# Run from ios/, after the shared framework, strings and Xcode project are made.
# A picture that can't be taken is left out rather than failing the build.
set -uo pipefail
WAY=$1; OUT=$2; mkdir -p "$OUT"
APP=fi.paso.pagevox
WIKI=https://en.wikipedia.org/wiki/Speech_synthesis
DEVELOPER_DIR=$(xcode-select -p); export DEVELOPER_DIR

DUO=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
found = [d["udid"] for k, v in sorted(json.load(sys.stdin)["devices"].items()) for d in v if "iPhone Duo" in d["name"]]
print(found[-1] if found else "")')
[ -n "$DUO" ] || { echo "no iPhone Duo simulator"; exit 1; }
xcrun simctl boot "$DUO"
HUB=$(find "$DEVELOPER_DIR/.." -maxdepth 4 \( -iname "DeviceHub.app" -o -iname "Device Hub.app" \) 2>/dev/null | head -1)
echo "Device Hub: $HUB"
open -a "$HUB" --args -CurrentDeviceUDID "$DUO"

xcodebuild build -project PageVox.xcodeproj -scheme PageVox -configuration Debug \
  -destination "id=$DUO" -derivedDataPath "$RUNNER_TEMP/simulator" \
  COMPILER_INDEX_STORE_ENABLE=NO > "$RUNNER_TEMP/simulator.log" 2>&1 \
  || { grep "error:" "$RUNNER_TEMP/simulator.log" | sort -u; exit 1; }
xcrun simctl bootstatus "$DUO" > /dev/null
xcrun simctl install "$DUO" "$RUNNER_TEMP/simulator/Build/Products/Debug-iphonesimulator/PageVox.app"

blank() { # true when the picture is one plain colour: that screen is off
  sips -Z 32 -s format bmp "$1" --out "$RUNNER_TEMP/tiny.bmp" > /dev/null
  python3 -c 'import sys; d = open(sys.argv[1], "rb").read()[200:]; sys.exit(len(set(d)) > 4)' "$RUNNER_TEMP/tiny.bmp"
}

# Device Hub's three buttons under the phone are closed, half open and open. They are
# found by where they are: the window has the same size on every one of these Macs,
# and what they are called has already changed once.
unfold() {
  for try in 1 2 3 4 5 6; do
    osascript -e 'tell application "Device Hub" to activate' -e 'delay 1' \
      -e 'tell application "System Events" to click at {743, 679}' 2>&1 | tail -1
    sleep 4
    xcrun simctl io "$DUO" screenshot --display=primary-1 "$RUNNER_TEMP/inner.png" > /dev/null 2>&1
    blank "$RUNNER_TEMP/inner.png" || { echo "open"; return; }
    screencapture -x "$OUT/unfold-$try.png"
  done
  echo "could not open it"
}

shot() { # name, launch arguments...
  local name=$1; shift
  xcrun simctl launch --terminate-running-process "$DUO" $APP "$@" > /dev/null
  sleep 7
  xcrun simctl io "$DUO" screenshot --display=primary "$OUT/$name-outer.png" 2>&1 | grep -i error
  xcrun simctl io "$DUO" screenshot --display=primary-1 "$OUT/$name-inner.png" 2>&1 | grep -i error
}

[ "$WAY" = Open ] && unfold
xcrun simctl ui "$DUO" appearance dark
shot "$WAY-dark-manual" -lastUrl "" -prepare YES
shot "$WAY-dark-wiki" -lastUrl "$WIKI" -prepare YES
shot "$WAY-dark-library" -lastUrl "" -show library
xcrun simctl ui "$DUO" appearance light
shot "$WAY-light-manual" -lastUrl "" -prepare YES
screencapture -x "$OUT/$WAY-desktop.png"
applog() { cat "$(xcrun simctl get_app_container "$DUO" $APP data)/Documents/pvlog.txt" 2>&1 | tail -${1:-80}; }
echo "--- colours"; applog | grep colors | cut -c8- | sort | uniq -c

# Does reading go on? The manual, read aloud for 50 seconds: every sentence that
# starts is in the app's log. Nobody hears it; what counts is that it gets far past
# the three sentences that are rendered before the first one has been spoken.
if [ "$WAY" = Closed ]; then
  xcrun simctl launch --terminate-running-process "$DUO" $APP -lastUrl "" -play YES > /dev/null
  sleep 50
  echo "--- reading"; applog 60 | grep -v colors
fi
ls -la "$OUT"

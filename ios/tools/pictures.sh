#!/bin/bash
# Pictures of the app in a simulated iPhone Duo, taken on GitHub's Mac: there is no
# Mac here to look at a layout on. Both of its screens, closed and open, in dark and
# light, on a page that follows the phone's setting (the manual) and one that is
# always light (a plain Wikipedia article).
#   pictures.sh <folder for the pictures>
# Run from ios/, after the shared framework, strings and Xcode project are made.
# A picture that can't be taken is left out rather than failing the build.
set -uo pipefail
OUT=$1; mkdir -p "$OUT"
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

press() { # one of Device Hub's buttons (Open, Closed, …) by its name
  osascript - "$1" <<'S' 2>&1 | tail -3
on run argv
  tell application "System Events" to tell (first process whose name contains "Device")
    set frontmost to true
    delay 0.5
    repeat with e in (entire contents of window 1)
      try
        if class of e is in {button, radio button, checkbox} then
          set t to ""
          try
            set t to (description of e) & "|" & (title of e as text) & "|" & (help of e as text)
          end try
          if t contains (item 1 of argv) then
            click e
            return "pressed " & t
          end if
        end if
      end try
    end repeat
    return "no " & (item 1 of argv)
  end tell
end run
S
}

shot() { # name, launch arguments...
  local name=$1; shift
  xcrun simctl launch --terminate-running-process "$DUO" $APP "$@" > /dev/null
  sleep 9
  xcrun simctl io "$DUO" screenshot --display=primary "$OUT/$name-outer.png" 2>&1 | grep -i error
  xcrun simctl io "$DUO" screenshot --display=primary-1 "$OUT/$name-inner.png" 2>&1 | grep -i error
}

for way in Closed Open; do
  press "$way"; sleep 3
  xcrun simctl ui "$DUO" appearance dark
  shot "$way-dark-manual" -lastUrl "" -prepare YES
  shot "$way-dark-wiki" -lastUrl "$WIKI" -prepare YES
  shot "$way-dark-library" -lastUrl "" -show library
  xcrun simctl ui "$DUO" appearance light
  shot "$way-light-manual" -lastUrl "" -prepare YES
done
screencapture -x "$OUT/desktop.png"
xcrun simctl spawn "$DUO" log show --last 5m --predicate 'process == "PageVox" AND messageType == fault' 2>/dev/null | tail -20
ls -la "$OUT"

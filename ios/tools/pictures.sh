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

opened() { # true once the inner screen shows something
  sleep 4
  xcrun simctl io "$DUO" screenshot --display=primary-1 "$RUNNER_TEMP/inner.png" > /dev/null 2>&1
  ! blank "$RUNNER_TEMP/inner.png"
}

# Unfolding the simulated phone is Device Hub's to do, and it has no command for
# it: only its window. Its three buttons under the phone are closed, half open and
# open. Three ways of pressing the last one are tried, since the first ones written
# here did nothing, and what the app offers is printed for the next attempt.
unfold() {
  osascript <<'S' 2>&1 | head -40
tell application "System Events"
  set out to ""
  repeat with p in (every process whose name contains "Device")
    set out to out & "process " & (name of p) & ", windows " & (count of windows of p) & linefeed
  end repeat
  try
    tell process "Device Hub"
      set frontmost to true
      repeat with m in {"Device", "Controls", "View"}
        set out to out & m & ": "
        repeat with i in (every menu item of menu 1 of menu bar item m of menu bar 1)
          try
            set out to out & (name of i) & " | "
          end try
        end repeat
        set out to out & linefeed
      end repeat
    end tell
  on error e
    set out to out & "error: " & e & linefeed
  end try
  return out
end tell
S
  echo "1: a click on the button"
  osascript -e 'tell application "System Events" to tell process "Device Hub" to set frontmost to true' \
    -e 'delay 1' -e 'tell application "System Events" to click at {743, 679}' 2>&1 | tail -1
  opened && { echo "open"; return; }
  screencapture -x "$OUT/unfold-1.png"

  echo "2: a mouse event"
  cat > "$RUNNER_TEMP/click.swift" <<'S'
import CoreGraphics
import Foundation
let p = CGPoint(x: 743, y: 679)
CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
usleep(200_000)
for type in [CGEventType.leftMouseDown, .leftMouseUp] {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(120_000)
}
S
  swift "$RUNNER_TEMP/click.swift" 2>&1 | tail -2
  opened && { echo "open"; return; }
  screencapture -x "$OUT/unfold-2.png"

  echo "3: a menu item"
  osascript <<'S' 2>&1 | tail -3
tell application "System Events" to tell process "Device Hub"
  set frontmost to true
  repeat with m in {"Device", "Controls"}
    repeat with i in (every menu item of menu 1 of menu bar item m of menu bar 1)
      try
        set n to name of i
        if n is in {"Open", "Opened", "Unfold", "Unfolded", "Fully Open", "Open Device"} then
          click i
          return "clicked " & n
        end if
      end try
    end repeat
  end repeat
  return "no such menu item"
end tell
S
  opened && { echo "open"; return; }
  screencapture -x "$OUT/unfold-3.png"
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
# The series shelf, on a library that has two stories in parts ("-demo YES" puts
# them there, with a pronunciation list), and the sleep timer's mark on the scrubber.
shot "$WAY-dark-series" -lastUrl "" -demo YES -show series
xcrun simctl ui "$DUO" appearance light
shot "$WAY-light-manual" -lastUrl "" -prepare YES -sleep 30
shot "$WAY-light-series" -lastUrl "" -demo YES -show series
shot "$WAY-light-history" -lastUrl "" -show library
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
# The sleep timer and the pronunciation list, on the same page: a timer of one
# minute fades for its last half and then stops the reading, and the place goes
# back to where the fade began; the list changes what is said in the sentences
# that name the app. All of it is in the log.
if [ "$WAY" = Closed ]; then
  xcrun simctl launch --terminate-running-process "$DUO" $APP -lastUrl "" -demo YES -sleep 1 -play YES > /dev/null
  sleep 80
  echo "--- sleep timer and pronunciation"; applog 60 | grep -v colors
  shot "$WAY-light-pronunciation" -lastUrl "" -demo YES -show pronunciation
fi
# The same with a Kokoro voice chosen, on a long page. The phone's voice reads while
# the models download (about 150 MB) and load; then the log has "Kokoro: ready" and
# a line per sentence with how long it took to make. Its first sentences are kept
# as sound files, since nobody is here to hear the simulator. This run also hides
# the page from the lock screen: its "Lock screen:" lines must say PageVox and
# nothing else, where the run above them names the page.
if [ "$WAY" = Closed ]; then
  xcrun simctl launch --terminate-running-process "$DUO" $APP -lastUrl "$WIKI" \
    -selectedVoice "kokoro:am_puck" -hideNowPlaying YES -play YES > /dev/null
  sleep 200
  echo "--- Kokoro"; applog 150 | grep -v colors
  cp "$(xcrun simctl get_app_container "$DUO" $APP data)"/Documents/kokoro-*.wav "$OUT/" 2>&1 | tail -1
  du -sh "$(xcrun simctl get_app_container "$DUO" $APP data)/Library/Application Support/Kokoro" 2>&1 | tail -1
  # The voice list, with the Kokoro voices downloaded and one of them chosen.
  shot "$WAY-light-voices" -lastUrl "" -selectedVoice "kokoro:am_puck" -show voices
  shot "$WAY-light-settings" -lastUrl "" -hideNowPlaying YES -show settings
fi
# Does an answer given to a site outlast the app? A page that remembers a visit in
# a cookie with no date, as an age check does, opened twice with the app ended in
# between: the second picture has to say "kept". It also says what became of the
# page's two kinds of storage, which are WebKit's own to keep or drop.
if [ "$WAY" = Closed ]; then
  mkdir -p "$RUNNER_TEMP/site"
  cat > "$RUNNER_TEMP/site/gate.html" <<'HTML'
<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Gate</title>
<body style="font: 26px -apple-system; padding: 90px 24px">
<h1 id="a"></h1><p id="b"></p><p id="c"></p>
<script>
var had = /(^|; )gate=ok/.test(document.cookie);
var hadS = sessionStorage.getItem('gate') === 'ok', hadL = localStorage.getItem('gate') === 'ok';
document.cookie = 'gate=ok; path=/';
sessionStorage.setItem('gate', 'ok'); localStorage.setItem('gate', 'ok');
document.getElementById('a').textContent = 'Session cookie: ' + (had ? 'kept' : 'new');
document.getElementById('b').textContent = 'sessionStorage: ' + (hadS ? 'kept' : 'new');
document.getElementById('c').textContent = 'localStorage: ' + (hadL ? 'kept' : 'new');
</script>
HTML
  python3 -m http.server 8765 --bind 127.0.0.1 --directory "$RUNNER_TEMP/site" > /dev/null 2>&1 &
  SITE=$!
  sleep 1
  shot "$WAY-light-cookie-first" -lastUrl "http://127.0.0.1:8765/gate.html"
  echo "--- cookies, first visit"; applog 30 | grep -i "cookie"
  shot "$WAY-light-cookie-again" -lastUrl "http://127.0.0.1:8765/gate.html"
  echo "--- cookies, after the app was ended"; applog 30 | grep -i "cookie"
  # The other way they go: the app stays alive behind another app while iOS ends
  # WebKit's helper processes, the one that holds these cookies among them. The
  # app comes back, loads its page again, and the picture has to say "kept" again.
  xcrun simctl launch "$DUO" com.apple.Preferences > /dev/null
  sleep 4
  pkill -9 -f "com.apple.WebKit.Networking"; pkill -9 -f "com.apple.WebKit.WebContent"
  sleep 2
  xcrun simctl launch "$DUO" $APP > /dev/null
  sleep 9
  xcrun simctl io "$DUO" screenshot --display=primary "$OUT/$WAY-light-cookie-dropped-outer.png" 2>&1 | grep -i error
  echo "--- cookies, dropped under the app while it was away"; applog 40 | grep -iE "cookie|renderer"
  # Does Back outlast the app? A page that moves on to a second one by itself,
  # then the app behind another app (which is when the list is written), ended,
  # and started again with no page named: it has to open the second page with
  # one page to go back to, which the log's "History" line counts.
  cat > "$RUNNER_TEMP/site/a.html" <<'HTML'
<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>First</title>
<body style="font: 26px -apple-system; padding: 90px 24px"><h1>First page</h1>
<script>
addEventListener('load', function () { setTimeout(function () { location.href = 'b.html'; }, 1500); });
</script>
HTML
  cat > "$RUNNER_TEMP/site/b.html" <<'HTML'
<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Second</title>
<body style="font: 26px -apple-system; padding: 90px 24px"><h1>Second page</h1>
<p>The Back button has to lead to the first page after the app was ended.</p>
HTML
  shot "$WAY-light-back-first" -lastUrl "http://127.0.0.1:8765/a.html"
  xcrun simctl launch "$DUO" com.apple.Preferences > /dev/null
  sleep 4
  shot "$WAY-light-back-again"
  echo "--- Back, after the app was ended"; applog 40 | grep -iE "history|cookie"
  # Does the reading place outlast the app, also on a page that comes back short?
  # A page of 300 one-sentence paragraphs, the place put at sentence 281. Then the
  # app is ended, and the page comes back with its last 30 paragraphs arriving nine
  # seconds late: the place is looked for before they are there and can only be
  # guessed (about 253). Play, pressed after they have arrived, has to look again
  # and read from 281 or a couple before it, never from the guess. It is paused,
  # the app is ended once more, and the place it opens with has to be the one the
  # pause line named. All of it is in the log's "Place", "Reading from" and
  # "Paused" lines.
  long() { # paragraphs there at once, paragraphs that arrive late
    {
      echo '<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">'
      echo '<title>Long</title><body style="font: 20px -apple-system; padding: 60px 24px">'
      for i in $(seq 1 "$1"); do echo "<p>Sentence number $i of the long page stands here on its own.</p>"; done
      if [ "$2" -gt 0 ]; then
        echo "<script>setTimeout(function () { for (var i = $(($1 + 1)); i <= $(($1 + $2)); i++) {"
        echo "  var p = document.createElement('p');"
        echo "  p.textContent = 'Sentence number ' + i + ' of the long page stands here on its own.';"
        echo "  document.body.appendChild(p); } }, 9000);</script>"
      fi
    } > "$RUNNER_TEMP/site/long.html"
  }
  LONG="http://127.0.0.1:8765/long.html"
  placelog() { applog 80 | grep -iE "page|place|jump|reading from|resumed|paused|back to|sentence 2"; }
  long 300 0
  xcrun simctl launch --terminate-running-process "$DUO" $APP -lastUrl "$LONG" -prepare YES -seekTo 280 > /dev/null
  sleep 10
  echo "--- place: put at 281 of 300"; placelog
  sleep 1
  long 270 30
  xcrun simctl launch --terminate-running-process "$DUO" $APP -lastUrl "$LONG" -playAfter 20 -pauseAfter 38 > /dev/null
  sleep 44
  echo "--- place: after the app was ended, on a page that came back short"; placelog
  long 300 0
  xcrun simctl launch --terminate-running-process "$DUO" $APP -lastUrl "$LONG" > /dev/null
  sleep 10
  echo "--- place: after the app was ended again"; placelog
  # The log itself is kept over the app's restarts: the runs above are all in it.
  echo "--- the kept log"
  tail -30 "$(xcrun simctl get_app_container "$DUO" $APP data)/Library/Application Support/diagnostics.txt" 2>&1
  kill $SITE
fi
# Opening the phone with the app running: the layout changes from one side to two
# under a page that is already loaded, and the page has to come along.
if [ "$WAY" = Closed ]; then
  xcrun simctl launch --terminate-running-process "$DUO" $APP -lastUrl "" -prepare YES > /dev/null
  sleep 8
  echo "--- opening while running"
  unfold | tail -3
  sleep 5
  xcrun simctl io "$DUO" screenshot --display=primary-1 "$OUT/Unfolded-while-running-inner.png" 2>&1 | grep -i error
  applog 20 | grep -v colors
fi
ls -la "$OUT"

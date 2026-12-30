# PageVox for iPhone

The iPhone version of PageVox: a browser that reads pages aloud, with the screen
locked too, and with lock-screen controls. Built for one person's own phone:
there is no App Store release, and it is installed with a free Apple ID.

## What is shared with the Android app

- **The text logic and the page scripts.** `ios/shared` is a Kotlin
  Multiplatform build that compiles the Android app's own source files, in
  place, into a static framework (`PageVoxCore`): sentence splitting, narration
  clean-up, the end-of-article cut, chapters in text files, saved places, the
  rewind after a break, and the injected JavaScript for text extraction, tap
  detection, the follow-along highlight and reader mode. Both apps read a page
  in the same pieces. The Android unit tests of those files run on the iPhone
  simulator in every build, since Kotlin/Native has a regex engine of its own.
- **The words.** The interface strings are generated from the Android
  `strings.xml` files (English, Finnish, Swedish, German, French) at build time
  by `tools/android_strings.py`. Strings only the iPhone app has are in
  `PageVox/<lang>.lproj/iOS.strings`.
- **The manual**, the icon (drawn by `tools/make_icons.py` from the launcher
  icon's shapes), and the backup file format: a backup from one app restores
  into the other, apart from the chosen voice.

## What is the iPhone's own

- **Speech.** `SpeechPlayer.swift` renders each sentence with
  `AVSpeechSynthesizer.write` and plays it through the app's own audio engine,
  a couple of sentences ahead, so there are no gaps and iOS treats the app as an
  ordinary audio player: that is what keeps reading going with the screen
  locked. Speed is a time stretch on the engine, applied mid-sentence.
- **The Kokoro voices.** The iPhone's own voices are well behind Android's, so
  three voices of the open Kokoro-82M model can be chosen in Settings
  (`KokoroVoices.swift`, run by [FluidAudio](https://github.com/FluidInference/FluidAudio),
  Apache-2.0). They are downloaded on first use (about 150 MB), speak English
  only, and run on the CPU: from iOS 27 the Neural Engine is closed to an app in
  the background without an entitlement that a free Apple ID can't sign for. The
  phone's voice reads other languages, and any sentence Kokoro fails at.
- **A private lock screen.** Settings can hide what is being read from the
  system's player: the lock screen, Control Center, a car and a watch then get
  the app's name and the progress, and no title, section, site or picture.
- **Cookies that outlast the app.** WebKit drops every cookie without an expiry
  date when the app's process ends, which on an iPhone is whenever iOS wants the
  memory, so a site's age check or sign-in came back after any longer break.
  `SessionCookies.swift` writes them to a file and puts them back before the
  first page loads, which is what Android's web view does by itself. iOS also
  ends WebKit's network process under an app that is merely waiting behind
  another one, and the cookies go with it: a cookie of the app's own stands
  among them as a mark, and when it is gone the others are put back before the
  page is loaded again, instead of the loss being saved.
- **Back, after the app was ended.** The list of pages behind Back and Forward
  is the web view's and went with the app. WebKit's record of it
  (`interactionState`) is written to a file when the app leaves the screen and
  put back at launch, when the app opens the page that list ends on. "Clear
  history" removes the file.
- **A reading place that can be traced.** The lock screen's progress bar can't
  be dragged: as a slider it moved the place by minutes when a thumb brushed it
  on a phone being woken. The diagnostics log (Settings) is kept over the app's
  restarts in a file and names what moved the place: every jump with its cause
  (the slider, a tap, a skip, a headphone button), and for a page with a saved
  place, the place as saved and where it was found again. A saved place whose
  sentence is not in the text as first read is only a guess, and Play reads
  the page again before going by it.
- **A pronunciation list.** Settings holds "say this as that" for names and
  words a voice gets wrong. It changes only the text handed to the voice (the
  matching rules are in `shared/.../Pronunciation.kt`, unit-tested), so the
  highlight and tap-to-read still go by the page's own words.
- **A sleep timer**, in the menu: 15 to 60 minutes, or the end of the page. A
  timed stop fades over its last half minute and puts the place back to where
  the fade began. At the end of a page the next chapter is still opened, but
  not read, so the next day starts there.
- **A series shelf.** The library groups pages that are parts of one story:
  addresses that differ only in a small number (`chapter-7`, `part-07.html`,
  `/s/123/7/title`, `?chapter=7`), or text files of one folder
  (`shared/.../Series.kt`, unit-tested). A row shows the part reading is at and
  goes on with it, or with the next part once that one has been read to its
  end. A long number is taken for an id, not a part, so a news site's articles
  don't become a series.
- **Battery.** What costs most is making Kokoro's speech on the processor, so
  sentences made ahead of the voice are made at low priority, and at full speed
  only when the voice is about to need them (and for good if low priority proves
  too slow on the phone). The reading position is written to storage at most
  every quarter of a minute while reading goes on, not at every sentence;
  nothing is redrawn while the app is off the screen; and the page's picture
  isn't downloaded when the lock screen hides the page.
- **The browser**: WKWebView, with sign-in popups opened in the same view,
  HTTP sign-in prompts, other apps' links handed to the system, downloads
  handed to Safari, text size, find in page, and dark pages by inversion (WebKit
  has no forced dark mode).
- **The interface**: SwiftUI with Liquid Glass. The controls are one *system*
  toolbar: iOS stacks its buttons under the clock in iPhone Duo's side column,
  which a hand-drawn bar would leave as an empty strip, and shows an ordinary
  bottom bar elsewhere. The page's background colour continues to every edge.
  From 600 points wide (an open iPhone Duo, an iPad) the layout has two sides,
  which iOS keeps clear of the fold: the page, and beside it the text being read
  in large type (tap a sentence to read from it), the contents or the library.
- **Getting pages in**: an app can't be the system's browser without Apple's
  entitlement, so there is a share-sheet entry (the `PageVoxShare` extension,
  which opens `pagevox://open?url=…`) and Shortcuts actions (`Intents.swift`):
  Continue reading, Pause, Play or pause, and Read page aloud. The first three
  run in the background, so they suit the Action button.

Not carried over: becoming the system's browser for links, resuming from headphones
after iOS has closed the app, and the Android app's phone-call polling (iOS
reports calls to the app itself as an interruption).

## Building

There is no Mac on the development side. `.github/workflows/ios.yml` builds the
app on GitHub's Xcode 27 machine whenever `ios/` or the shared Android sources
change, or from the Actions tab (**iOS build → Run workflow**):

1. selects the newest Xcode and checks its iOS SDK is 27.1 or later (older SDKs
   run letterboxed on iPhone Duo);
2. runs the shared Kotlin tests on the iPhone simulator and builds the
   framework;
3. generates the strings and the Xcode project (XcodeGen, from `project.yml`);
4. builds the app unsigned and uploads `PageVox.ipa` as the run's artifact;
5. takes pictures of it in a simulated iPhone Duo, closed and open
   (`tools/pictures.sh`), as the artifact `pictures`.

To run the shared tests on a PC: `.\gradlew.bat -p ios\shared jvmTest`.

## Installing (Windows, free Apple ID)

1. Download the `PageVox-ipa` artifact from the run's page, or with
   `gh run download --name PageVox-ipa`, and unzip it.
2. Drag `PageVox.ipa` into [Sideloadly](https://sideloadly.io/) with the iPhone
   connected and unlocked, sign in with the Apple ID used for signing, and press
   **Start**.
3. The first time: turn on **Settings → Privacy & Security → Developer Mode**
   and trust the Apple ID under **Settings → General → VPN & Device
   Management**.

A free Apple ID's signature lasts 7 days; install the same file again before
then. Installing over the old copy keeps the library and positions; deleting the
app first doesn't (use **Settings → Back up to a file** to be safe).

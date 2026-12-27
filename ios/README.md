# PageVox for iPhone — trial

A small trial app, not the port. It answers three questions on a real iPhone
before any of the Android app's logic is carried over:

1. Does a page keep being read aloud with the screen locked?
2. Does the lock screen show a player whose buttons work?
3. Does the build-on-GitHub, install-from-Windows route work at all?

It opens a page, reads it with the system voice, and keeps a log of what
happened while the screen was off. The **Direct / Rendered** switch picks one of
two ways of speaking, since which one survives the lock screen is not known in
advance:

- **Direct**: the system speaks the text itself (`AVSpeechSynthesizer.speak`).
- **Rendered**: the voice is rendered into the app's own audio engine
  (`AVSpeechSynthesizer.write`), so iOS sees an ordinary audio player. That is
  the iPhone counterpart of the Android app's silent track.

## Building

There is no Mac on the development side. `.github/workflows/ios-trial.yml`
builds the app on a GitHub-hosted Mac whenever `ios/` changes, or from the
Actions tab (**iOS trial build → Run workflow**). The Xcode project is generated
from `project.yml` by XcodeGen on that machine and is not kept in git. The app is
built unsigned; the run's artifact `PageVoxTrial-ipa` holds `PageVoxTrial.ipa`.

## Installing (Windows, free Apple ID)

1. Download the artifact from the run's page, or with
   `gh run download --name PageVoxTrial-ipa`, and unzip it.
2. Install [Sideloadly](https://sideloadly.io/), and the iTunes and iCloud it
   asks for. Connect the iPhone by cable and tap **Trust** on the phone.
3. Drag `PageVoxTrial.ipa` into Sideloadly, enter your Apple ID and press
   **Start**. Sideloadly signs it with your free account.
4. On the iPhone, turn on **Settings → Privacy & Security → Developer Mode**
   (it appears after the first install attempt) and restart when asked.
5. Trust the app: **Settings → General → VPN & Device Management**, your Apple
   ID, **Trust**.

With a free Apple ID the app stops opening after 7 days and has to be installed
again the same way. Installing over the old copy keeps its data; deleting it
first doesn't. A free account can have 3 such apps at a time.

## What to try

1. Open a long article, choose **Rendered**, press Play and lock the phone.
   Does it keep reading, and for how long? Leave it for 5–10 minutes.
2. Wake the screen without unlocking. Is there a player with the page's title?
   Do pause, play and the skip buttons work?
3. The same with **Direct**.
4. AirPods or other headphones: do their buttons pause and resume?
5. A call or Siri while it reads: does it stop, and does it go on afterwards?
6. Open the log (the list icon next to the address), press **Copy**, and paste
   it into the chat.

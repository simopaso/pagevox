import AVFoundation
import MediaPlayer
import NaturalLanguage
import PageVoxCore
import UIKit
import WebKit

/// The page being read and the reading itself: the Android app's
/// PlaybackDataRepository and PlaybackService in one, since an iPhone app with
/// background audio keeps running as one process with its UI.
///
/// The position has one home here, [index], and is written to the page's history
/// entry at every sentence, with the sentence's anchor (see ReadingPlace.kt), so a
/// page that changed is found again by its text, not its number.
@MainActor
final class Narrator: ObservableObject {
    @Published private(set) var pageUrl: String?
    @Published private(set) var title = ""
    /// Verbatim page text: what is shown, highlighted and matched against taps.
    @Published private(set) var display: [String] = []
    @Published private(set) var sectionStarts: [Int] = []
    @Published private(set) var sectionTitles: [String] = []
    @Published private(set) var index = 0
    @Published private(set) var isPlaying = false {
        didSet { if isPlaying != oldValue { KokoroVoices.shared.reading = isPlaying } }
    }
    /// The sleep timer: when reading is to stop by itself.
    @Published private(set) var sleep: SleepChoice = .off
    /// Reading moved on to a chapter by itself; the screen loads it to follow.
    @Published private(set) var advancedTo: String?
    @Published private(set) var log: [String] = []

    private(set) var language: String?
    /// What the text itself looks like, whatever the page says: see Voices.reading.
    private var detectedLanguage: String?
    private(set) var nextUrl: String?
    /// The cleaned text the voice reads, at the same indices as [display].
    private var spoken: [String] = []
    /// [spoken] with the user's pronunciation list applied: what the voice is
    /// handed. Made once per page and per change of the list, not per play.
    private var voiced: [String] = []
    private var voicedWith: [Pronunciation] = []
    /// When a timed sleep timer runs out.
    private(set) var sleepEndsAt: Date?
    private var sleepTask: Task<Void, Never>?
    /// The sentence that was being read when the sleep timer began to fade.
    private var fadeFrom: Int?
    /// The last half minute before a timed stop gets quieter and quieter.
    private static let sleepFade: TimeInterval = 30
    private var durationsMs: [Int64] = []
    private var imageUrl: String?
    private var artwork: MPMediaItemArtwork?
    private var pausedByInterruption = false
    private var observers: [NSObjectProtocol] = []

    private let store: Store
    #if DEBUG
    private var lastShown = ""
    #endif
    private let speech = SpeechPlayer()
    private let chapters = ChapterLoader()

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    init(store: Store) {
        self.store = store
        speech.rate = Float(store.speechRate)
        speech.onSentenceStart = { [weak self] i in self?.sentenceStarted(i) }
        speech.onQueueEnd = { [weak self] in self?.pageFinished() }
        speech.onLog = { [weak self] in self?.note($0) }
        KokoroVoices.shared.onLog = { [weak self] in self?.note($0) }
        KokoroVoices.shared.reportLastRun()
        // Loaded now, so that it is there by the time play is pressed. Only when
        // one is the chosen voice: it is a few hundred megabytes of memory.
        if KokoroVoices.name(of: store.selectedVoice) != nil { KokoroVoices.shared.prepare() }
        setUpRemoteCommands()
        observeAudioSession()
    }

    var hasPage: Bool { !display.isEmpty }
    /// How much text the page held when it was read; see AppModel.rereadIfGrown.
    private(set) var sourceChars = 0
    var remainingMs: Int64 { remainingMs(from: index) }

    func isReading(_ url: String) -> Bool {
        pageUrl.map { normalizeForCompare($0) == normalizeForCompare(url) } ?? false
    }

    func sectionTitle(at i: Int) -> String? {
        guard let at = sectionStarts.lastIndex(where: { $0 <= i }), at < sectionTitles.count else { return nil }
        let t = sectionTitles[at]
        return t.isEmpty ? nil : t
    }

    func remainingMs(from i: Int) -> Int64 {
        guard i < durationsMs.count else { return 0 }
        return durationsMs[max(0, i)...].reduce(0, +)
    }

    /// The language the first few paragraphs are written in, when there is enough
    /// text to say and the answer is clear.
    private static func detectLanguage(_ sentences: [String]) -> String? {
        var sample = ""
        for sentence in sentences {
            sample += sentence + " "
            if sample.count > 1500 { break }
        }
        guard sample.count >= 200 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first, best.value > 0.8 else { return nil }
        return best.key.rawValue
    }

    // MARK: - The page

    /// Makes [url] the page being read, from its extracted blocks. Reading of
    /// another page stops. [startAt] is where its position is, or nil to look up
    /// its saved place in history.
    func setPage(url: String, title: String, extraction ex: Extraction, startAt: Int? = nil) {
        if isPlaying { stop() }
        let n = TextCore.shared.narrate(texts: ex.texts, tags: ex.tags, language: ex.lang)
        pageUrl = url
        self.title = readableTitle(title, url: url)
        display = n.display
        spoken = n.spoken
        sectionStarts = n.sectionStarts.map { $0.intValue }
        sectionTitles = n.sectionTitles
        language = ex.lang.isEmpty ? nil : ex.lang
        detectedLanguage = Narrator.detectLanguage(n.spoken)
        nextUrl = acceptNextUrl(page: url, candidate: ex.next)
        imageUrl = isWebUrl(ex.image) ? ex.image : nil
        durationsMs = n.display.map(Narrator.estimateMs)
        sourceChars = ex.chars
        applyPronunciations()
        store.setNext(url: url, next: nextUrl)
        index = min(startAt ?? savedPlace(for: url), max(0, display.count - 1))
        // A sleep timer's fade that runs over a chapter's end goes back to a
        // place in the new chapter, not to the old one's sentence number.
        if fadeFrom != nil { fadeFrom = index }
        note("Page: \(display.count) sentences, \(sectionStarts.count) sections, language \(language ?? "-")")
        loadArtwork()
        updateNowPlaying()
    }

    func updateTitle(_ t: String, for url: String) {
        guard isReading(url) else { return }
        title = readableTitle(t, url: url)
        updateNowPlaying()
    }

    /// The saved place on [url]'s history entry, found again by its text.
    private func savedPlace(for url: String) -> Int {
        guard let p = store.page(for: url), p.position > 0 else { return 0 }
        return Int(TextCore.shared.locate(index: Int32(p.position), anchor: p.anchor,
                                          sentenceCount: Int32(p.sentenceCount), sentences: display))
    }

    /// The pronunciation list over the page's sentences.
    private func applyPronunciations() {
        let list = store.pronunciations.filter { !$0.word.trimmingCharacters(in: .whitespaces).isEmpty }
        voicedWith = store.pronunciations
        voiced = list.isEmpty ? spoken
            : TextCore.shared.pronounce(texts: spoken, words: list.map(\.word), sayAs: list.map(\.sayAs))
        if !list.isEmpty, voiced.count == spoken.count {
            let changed = zip(voiced, spoken).filter { $0 != $1 }.count
            note("Pronunciation: \(list.count) entries, \(changed) of \(spoken.count) sentences said differently")
        }
    }

    /// The list was edited: the sentence being read starts again as it now sounds.
    func pronunciationsChanged() {
        guard store.pronunciations != voicedWith else { return }
        applyPronunciations()
        if isPlaying { play(from: index) }
    }

    /// The UI followed a chapter change; nothing more to follow.
    func followedAdvance() { advancedTo = nil }

    // MARK: - Controls

    /// Plays from [from], or from the current place. [resume] is the Play
    /// button's: after a long break it starts a couple of sentences back, as on
    /// Android. Taps, skips, the scrubber and chapters pass false.
    func play(from: Int? = nil, resume: Bool = false) {
        guard !spoken.isEmpty else { return }
        activateSession()
        var start = min(from ?? index, spoken.count - 1)
        // A jump made during the sleep timer's fade is where the fade now began:
        // the timer must not undo it when it stops the reading.
        if from != nil, fadeFrom != nil { fadeFrom = start }
        if resume, from == nil, let last = store.lastSpokenAt {
            let breakMs = Int64(Date().timeIntervalSince(last) * 1000)
            start = Int(TextCore.shared.rewind(index: Int32(start), breakMs: breakMs,
                                               sectionStarts: sectionStarts.map { KotlinInt(int: Int32($0)) }))
            if start != index { note("Back to \(start + 1) after a break") }
        }
        // Restarts the break clock for every start, explicit ones too: otherwise
        // a tapped sentence would be rewound as well.
        store.lastSpokenAt = Date()
        speech.rate = Float(store.speechRate)
        if fadeFrom == nil { speech.volume = 1 }
        isPlaying = true
        pausedByInterruption = false
        if from == nil && start == index && speech.resume() {
            note("Resumed at \(index + 1)")
            updateNowPlaying()
            return
        }
        let voice = Voices.reading(language: language, detected: detectedLanguage, selected: store.selectedVoice)
        let system = voice.system
        var who = "\(system?.name ?? "default") (\(system?.language ?? "-"), quality \(system.map(Voices.rank) ?? 0))"
        if case .kokoro(let name, _) = voice {
            // Also the retry after a download that failed.
            KokoroVoices.shared.prepare()
            who = "Kokoro \(name)" + (KokoroVoices.shared.isUsable ? "" : ", not ready") + "; behind it \(who)"
        }
        note("Voice: \(who), text looks \(detectedLanguage ?? "-"), speed \(store.speechRate)")
        let texts = voiced.count == spoken.count ? voiced : spoken
        let headings = Set(sectionStarts)
        let items = texts.indices.map { SpeechItem(text: texts[$0], pauseBefore: headings.contains($0)) }
        speech.start(items: items, at: start, voice: voice)
    }

    func pause() {
        guard isPlaying else { return }
        isPlaying = false
        speech.pause()
        // A fade that was under way ends here: the next Play is at full volume.
        fadeFrom = nil
        speech.volume = 1
        store.lastSpokenAt = Date()
        persist(index)
        store.flush()
        note("Paused at \(index + 1)")
        updateNowPlaying()
    }

    func toggle() { isPlaying ? pause() : play(resume: true) }

    func stop() {
        if isPlaying { persist(index) }
        isPlaying = false
        speech.stop()
        store.flush()
        updateNowPlaying()
    }

    // MARK: - Sleep timer

    /// Stops reading by itself: after so many minutes, with the last half minute
    /// fading out, or at the end of the page being read. One use: it is off again
    /// once it has stopped the reading. The minutes run by the clock, paused or
    /// not, as a kitchen timer does.
    func setSleep(_ choice: SleepChoice) {
        sleepTask?.cancel()
        sleepTask = nil
        fadeFrom = nil
        speech.volume = 1
        sleep = choice
        sleepEndsAt = nil
        switch choice {
        case .off: note("Sleep timer: off")
        case .endOfPage: note("Sleep timer: at the end of this page")
        case .minutes(let minutes):
            note("Sleep timer: \(minutes) min")
            let end = Date().addingTimeInterval(Double(minutes) * 60)
            sleepEndsAt = end
            sleepTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    let left = end.timeIntervalSinceNow
                    if left <= 0 { return self.sleepNow() }
                    if left > Narrator.sleepFade {
                        // Looked at again at least every 20 s, in case the
                        // phone's clock and the wait disagree.
                        try? await Task.sleep(nanoseconds: UInt64(min(left - Narrator.sleepFade, 20) * 1_000_000_000))
                    } else {
                        self.fade(left)
                        try? await Task.sleep(nanoseconds: 500_000_000)
                    }
                }
            }
        }
    }

    /// Minutes until a timed sleep timer stops the reading, rounded up.
    var sleepMinutesLeft: Int? {
        guard let end = sleepEndsAt else { return nil }
        return max(1, Int((end.timeIntervalSinceNow / 60).rounded(.up)))
    }

    private func fade(_ left: TimeInterval) {
        guard isPlaying else { return }
        if fadeFrom == nil {
            fadeFrom = index
            note("Sleep timer: fading out from \(index + 1)")
        }
        speech.volume = Float(max(0.04, left / Narrator.sleepFade))
    }

    private func sleepNow() {
        let from = fadeFrom
        sleepTask = nil
        sleepEndsAt = nil
        fadeFrom = nil
        sleep = .off
        guard isPlaying else {
            speech.volume = 1
            // Paused by a phone call: reading must not start again after it.
            pausedByInterruption = false
            return note("Sleep timer: ran out while reading was paused")
        }
        note("Sleep timer: stopping")
        pause()
        // Back to where the fade began: the last half minute was heard half
        // asleep, if at all. Also the start of that sentence, not its middle.
        seek(to: from ?? index)
    }

    func skipSentence(_ delta: Int) {
        guard !display.isEmpty else { return }
        seek(to: index + delta)
    }

    /// The next or previous section; a plain sentence skip on a page without
    /// headings, so the gesture never feels dead. Backwards from inside a section
    /// goes to its start, as on Android.
    func skipSection(_ forward: Bool) {
        guard !display.isEmpty else { return }
        if sectionStarts.isEmpty { return skipSentence(forward ? 1 : -1) }
        if forward {
            guard let next = sectionStarts.first(where: { $0 > index }) else { return }
            seek(to: next)
        } else {
            seek(to: sectionStarts.last(where: { $0 < index }) ?? 0)
        }
    }

    /// Moves to sentence [i]; keeps playing if it was.
    func seek(to i: Int) {
        guard !display.isEmpty else { return }
        let target = min(max(i, 0), display.count - 1)
        if isPlaying {
            play(from: target)
        } else {
            speech.invalidate()
            index = target
            persist(target)
            updateNowPlaying()
        }
    }

    func setRate(_ rate: Double) {
        store.speechRate = rate
        speech.rate = Float(rate)
        updateNowPlaying()
    }

    /// A new voice takes over at the current sentence.
    func voiceChanged() {
        if isPlaying { play(from: index) }
    }

    // MARK: - Progress

    private func sentenceStarted(_ i: Int) {
        DebugLog.write("sentence \(i + 1)")
        index = i
        persist(i)
        updateNowPlaying()
    }

    private func persist(_ i: Int) {
        guard let url = pageUrl, i < display.count else { return }
        store.updateReadingPosition(url: url, index: i, sentenceCount: display.count,
                                    remainingMs: remainingMs(from: i),
                                    anchor: TextCore.shared.anchor(sentence: display[i]),
                                    spokenAt: isPlaying ? Date() : nil)
    }

    /// ~150 words a minute plus a pause, as the Android app estimates.
    private static func estimateMs(_ sentence: String) -> Int64 {
        let words = sentence.split(whereSeparator: \.isWhitespace).count
        return max(500, Int64(words) * 400 + 250)
    }

    // MARK: - End of page, next chapter

    private func pageFinished() {
        // With the sleep timer set to the end of the page, the next chapter is
        // still found and opened, so that tomorrow starts there: but not read.
        guard store.continueToNextFile, let url = pageUrl else { return finish() }
        // The engine keeps running while the next chapter loads, so the app stays
        // a playing audio app with the screen off, as the Android service keeps
        // playWhenReady through the gap.
        speech.idle()
        note("End of page, looking for the next chapter")
        let readerMode = store.readerMode
        let language = self.language
        let next = nextUrl
        Task { [weak self] in
            if isTextDocument(url) {
                let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
                if let file = await fetchNextTextFile(current: url, cookies: cookies) {
                    var ex = Extraction()
                    ex.lang = language ?? ""
                    ex.texts = [file.text]
                    ex.tags = [""]
                    self?.adoptChapter(url: file.url, title: "", extraction: ex)
                    return
                }
            } else if let next, let chapter = await self?.chapters.load(next, readerMode: readerMode) {
                self?.adoptChapter(url: chapter.url, title: chapter.title, extraction: chapter.extraction)
                return
            }
            self?.note("No next chapter")
            self?.finish()
        }
    }

    private func adoptChapter(url: String, title: String, extraction: Extraction) {
        guard isPlaying else { return }
        note("Next chapter: \(url)")
        let asleep = sleep == .endOfPage
        isPlaying = false
        if let old = pageUrl { store.markDone(url: old) }
        store.addHistory(url: url, title: readableTitle(title, url: url))
        setPage(url: url, title: title, extraction: extraction, startAt: 0)
        advancedTo = url
        guard asleep else { return play(from: 0) }
        sleep = .off
        speech.stop()
        persist(0)
        store.flush()
        note("Sleep timer: stopped at the start of the next chapter")
        updateNowPlaying()
    }

    /// The end of the page: a finished page starts from the top next time.
    private func finish() {
        isPlaying = false
        speech.stop()
        if sleep == .endOfPage { sleep = .off }
        index = 0
        persist(0)
        if let url = pageUrl { store.markDone(url: url) }
        store.flush()
        note("Finished")
        updateNowPlaying()
    }

    // MARK: - Audio session

    private func activateSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            // Spoken audio with no mixing options: that is what makes this the
            // "now playing" app, and what lets other audio pause us.
            try session.setCategory(.playback, mode: .spokenAudio, options: [])
            // Speech needs no quick response from the sound hardware, and the
            // fewer times a second it asks for sound, the less power it takes. iOS
            // gives what the output allows, which may be less than asked.
            try? session.setPreferredIOBufferDuration(0.09)
            try session.setActive(true)
        } catch {
            note("Audio session failed: \(error.localizedDescription)")
        }
    }

    private func observeAudioSession() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                        queue: .main) { [weak self] n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let options = AVAudioSession.InterruptionOptions(
                rawValue: n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            SpeechPlayer.onMain { self?.interrupted(type, options) }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil,
                                        queue: .main) { [weak self] n in
            let reason = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            SpeechPlayer.onMain { self?.routeChanged(reason) }
        })
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil,
                                        queue: .main) { [weak self] _ in
            SpeechPlayer.onMain { self?.engineReconfigured() }
        })
    }

    /// A call, Siri, an alarm, another app's audio: iOS stops our engine. Reading
    /// goes on afterwards only if iOS says it may and it was us that stopped.
    private func interrupted(_ type: AVAudioSession.InterruptionType?, _ options: AVAudioSession.InterruptionOptions) {
        switch type {
        case .began?:
            note("Interrupted")
            speech.invalidate()
            if isPlaying {
                isPlaying = false
                pausedByInterruption = true
                store.lastSpokenAt = Date()
                persist(index)
                store.flush()
                updateNowPlaying()
            }
        case .ended?:
            note("Interruption over" + (options.contains(.shouldResume) ? ", resuming" : ""))
            if pausedByInterruption && options.contains(.shouldResume) { play(from: index) }
            pausedByInterruption = false
        default:
            break
        }
    }

    private func routeChanged(_ reason: AVAudioSession.RouteChangeReason?) {
        // Headphones out: stop rather than carry on through the speaker.
        guard reason == .oldDeviceUnavailable, isPlaying else { return }
        note("Headphones disconnected")
        pause()
    }

    /// The output changed under the engine (headphones in, a Bluetooth device):
    /// iOS stops it, so the sentence starts again on the new output.
    private func engineReconfigured() {
        note("Audio output changed")
        speech.invalidate()
        if isPlaying { play(from: index) }
    }

    // MARK: - Lock screen

    private func setUpRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget(handler: Narrator.command(self) { $0.play(resume: true) })
        c.pauseCommand.addTarget(handler: Narrator.command(self) { $0.pause() })
        c.togglePlayPauseCommand.addTarget(handler: Narrator.command(self) { $0.toggle() })
        // Next/previous are a section, as headphone buttons are on Android; on a
        // page without headings, a sentence.
        c.nextTrackCommand.addTarget(handler: Narrator.command(self) { $0.skipSection(true) })
        c.previousTrackCommand.addTarget(handler: Narrator.command(self) { $0.skipSection(false) })
        c.changePlaybackPositionCommand.addTarget(handler: Narrator.positionCommand(self))
    }

    nonisolated private static func command(
        _ narrator: Narrator, _ action: @escaping @MainActor (Narrator) -> Void
    ) -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        return { [weak narrator] _ in
            SpeechPlayer.onMain { if let narrator { action(narrator) } }
            return .success
        }
    }

    nonisolated private static func positionCommand(
        _ narrator: Narrator
    ) -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        return { [weak narrator] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let ms = Int64(e.positionTime * 1000)
            SpeechPlayer.onMain { narrator?.seek(toMs: ms) }
            return .success
        }
    }

    /// The lock screen's scrubber is on the estimated timeline: find the sentence.
    private func seek(toMs ms: Int64) {
        var sum: Int64 = 0
        for (i, d) in durationsMs.enumerated() {
            if sum + d > ms { return seek(to: i) }
            sum += d
        }
        seek(to: durationsMs.count - 1)
    }

    /// After a setting that changes what the system's player shows.
    func refreshNowPlaying() {
        if artwork == nil { loadArtwork() }
        updateNowPlaying()
    }

    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard hasPage, let url = pageUrl else {
            center.nowPlayingInfo = nil
            return
        }
        let site = URL(string: url)?.host.map { String($0.trimmingPrefix("www.")) } ?? ""
        let elapsed = durationsMs.prefix(index).reduce(0, +)
        let total = durationsMs.reduce(0, +)
        // The system shows this on the lock screen, and there anyone who picks
        // the phone up can read it. With the setting on, nothing about the page
        // leaves the app: no title, no section, no site and no picture, only the
        // app's name and how far the reading is. iOS has one description of what
        // is playing for the lock screen, Control Center, a car and a watch
        // alike, and no dependable moment at which the phone is known to be
        // locked (the notice about protected data can come seconds late, with
        // the title already on the screen), so it is hidden everywhere.
        let hidden = store.hideNowPlaying
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: hidden ? "PageVox" : title,
            MPMediaItemPropertyPlaybackDuration: Double(total) / 1000,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(elapsed) / 1000,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? store.speechRate : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if !hidden {
            // The section being read where the page has them, as the Android
            // notification's subtitle.
            info[MPMediaItemPropertyArtist] = sectionTitle(at: index) ?? site
            info[MPMediaItemPropertyAlbumTitle] = site
        }
        info[MPMediaItemPropertyArtwork] = hidden ? Narrator.appArtwork : (artwork ?? Narrator.appArtwork)
        center.nowPlayingInfo = info
        #if DEBUG
        // For the reading tests (ios/tools/pictures.sh): what the lock screen was
        // given, once per change, since nothing can take its picture there.
        let shown = "\(info[MPMediaItemPropertyTitle] ?? "-") | \(info[MPMediaItemPropertyArtist] ?? "-")"
            + " | \(info[MPMediaItemPropertyAlbumTitle] ?? "-")"
            + " | picture \(hidden || artwork == nil ? "app" : "page")"
        if shown != lastShown {
            lastShown = shown
            note("Lock screen: " + shown)
        }
        #endif
    }

    private static let appArtwork: MPMediaItemArtwork? = {
        guard let image = UIImage(named: "Artwork") else { return nil }
        return Narrator.artwork(image)
    }()

    nonisolated private static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    /// The page's lead image (og:image), or the app's own. http(s) only.
    private func loadArtwork() {
        artwork = nil
        // Not fetched at all while the lock screen hides the page: a picture
        // nobody is shown is a download per chapter for nothing, all night.
        guard !store.hideNowPlaying, let s = imageUrl, let u = URL(string: s) else { return }
        let page = pageUrl
        Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: u), data.count < 8 * 1024 * 1024,
                  let image = UIImage(data: data) else { return }
            guard let self, self.pageUrl == page else { return }
            self.artwork = Narrator.artwork(image)
            self.updateNowPlaying()
        }
    }

    // MARK: - Diagnostics

    func note(_ message: String) {
        DebugLog.write(message)
        log.append("\(Self.clock.string(from: Date())) \(message)")
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }
}

/// When the sleep timer stops the reading.
enum SleepChoice: Hashable {
    case off
    case minutes(Int)
    /// When the page being read has been read to its end.
    case endOfPage

    /// What the menu offers.
    static let choices: [SleepChoice] = [.off, .minutes(15), .minutes(30), .minutes(45), .minutes(60), .endOfPage]
}

/// For the reading test in the simulator (ios/tools/pictures.sh): what happened,
/// in a file the build machine can read out of the app's folder. Debug builds only.
enum DebugLog {
    #if DEBUG
    private static let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("pvlog.txt")
    private static let started = Date()
    #endif

    static func write(_ line: String) {
        #if DEBUG
        let text = String(format: "%6.2f %@\n", Date().timeIntervalSince(started), line)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? Data(text.utf8).write(to: url)
        }
        #endif
    }

    static func reset() {
        #if DEBUG
        try? FileManager.default.removeItem(at: url)
        #endif
    }
}

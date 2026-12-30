import Combine
import SwiftUI
import UIKit

/// What ties the page on screen to the reading: the Android app's MainViewModel
/// and the reading half of MainScreen.
@MainActor
final class AppModel: ObservableObject {
    /// One for the whole app: the screen uses it, and so do the Shortcuts actions
    /// (Intents.swift), which can run with no screen at all.
    static let shared = AppModel()

    let store: Store
    let page = PageController()
    let narrator: Narrator

    /// Reading the page's text before Play can start: the play button's spinner.
    @Published private(set) var busy = false
    @Published var showLibrary = false
    @Published var showContents = false
    @Published var showSettings = false
    @Published var showLog = false
    /// The side beside the page on a wide screen: what it shows, and whether it is
    /// there at all.
    @Published var paneTab: PaneTab = .text
    @Published var paneHidden = false
    /// The wide, two-sided layout is on screen (an open iPhone Duo, an iPad).
    private(set) var isWide = false
    private var lastLayout = ""
    /// A page opened by "Read page aloud": read as soon as it has loaded. With the
    /// address that was showing when it was asked for, since the page that arrives
    /// can have another address than the one asked for (http to https, a phone
    /// version of the site), and all that is certain is that it isn't the old one.
    private var readWhenLoaded: (url: String, from: String, at: Date)?

    private var bag = Set<AnyCancellable>()
    /// The chapter reading moved on to, until the page on screen commits it.
    private var following: String?
    private var appActive = true
    /// Off the screen altogether (locked, or another app in front), where nothing
    /// that is drawn can be seen.
    private var inBackground = false
    private var redrawOwed = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        let store = Store()
        self.store = store
        narrator = Narrator(store: store)
        page.onCommit = { [weak self] in self?.pageCommitted($0) }
        page.onFinish = { [weak self] in self?.pageFinished($0) }
        page.onTitle = { [weak self] url, title in
            self?.store.updateTitle(url: url, title: title)
            self?.narrator.updateTitle(title, for: url)
        }
        page.onTapText = { [weak self] in self?.tapped($0) }
        page.onLog = { [weak self] in self?.narrator.note($0) }

        // Follow-along: the sentence being read, highlighted on the page.
        narrator.$index.combineLatest(narrator.$isPlaying)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in MainActor.assumeIsolated { self?.highlightCurrent() } }
            .store(in: &bag)
        narrator.$advancedTo.compactMap { $0 }.receive(on: DispatchQueue.main)
            .sink { [weak self] url in MainActor.assumeIsolated { self?.follow(url) } }
            .store(in: &bag)
        // Forward the parts' changes, so views watching the model redraw.
        for publisher in [store.objectWillChange.eraseToAnyPublisher(),
                          narrator.objectWillChange.eraseToAnyPublisher(),
                          page.objectWillChange.eraseToAnyPublisher()] {
            publisher.receive(on: DispatchQueue.main)
                .sink { [weak self] _ in MainActor.assumeIsolated { self?.partChanged() } }
                .store(in: &bag)
        }
        // Closed from the app switcher in the middle of a reading: the position
        // that was waiting to be written (Store.flush) is written.
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.store.flush()
                    self?.page.saveHistory()
                }
            })
        applyPageSettings()
        // The first page waits for the cookies that iOS dropped when the app last
        // ended (SessionCookies.swift), or a site's age check or sign-in would
        // have been asked again by the time they are back. A Shortcut may have
        // opened a page of its own meanwhile: then that one stays.
        let first = store.startUrl
        SessionCookies.shared.onLog = { [weak self] in self?.narrator.note($0) }
        SessionCookies.shared.onLate = { [weak self] in self?.page.loadAgain() }
        SessionCookies.shared.restore { [weak self] in
            guard let self else { return }
            guard self.page.webView.url == nil, !self.page.webView.isLoading else {
                return self.page.keepHistoryFromNow()
            }
            // With Back and Forward as they were, when the app was last on this
            // page (PageController.restoreHistory).
            if !self.page.restoreHistory(endingOn: first) { self.page.load(first) }
        }
        #if DEBUG
        // For the pictures (ios/tools/pictures.sh): "-show library", "-prepare YES".
        let demo = UserDefaults.standard
        DebugLog.reset()
        // "-playAfter 14": Play that many seconds in, for a page that has to be
        // looked at first. "-pauseAfter 25": the pause button, that long in.
        let playAfter = demo.integer(forKey: "playAfter")
        if demo.bool(forKey: "play") || playAfter > 0 {
            Task {
                try? await Task.sleep(nanoseconds: UInt64(max(playAfter, 2)) * 1_000_000_000)
                // The Play button's own path: it waits for a page that a slow
                // build machine is still starting, where reading the page here
                // directly gave up and the test read nothing.
                await startReading()
            }
        }
        let pauseAfter = demo.integer(forKey: "pauseAfter")
        if pauseAfter > 0 {
            Task {
                try? await Task.sleep(nanoseconds: UInt64(pauseAfter) * 1_000_000_000)
                narrator.pause()
            }
        }
        switch demo.string(forKey: "show") {
        case "library", "series": showLibrary = true
        case "contents": showContents = true
        case "settings", "voices", "pronunciation": showSettings = true
        default: break
        }
        // "-sleep 1": the sleep timer, set as the menu would set it.
        if demo.integer(forKey: "sleep") > 0 { narrator.setSleep(.minutes(demo.integer(forKey: "sleep"))) }
        if demo.bool(forKey: "prepare") {
            Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await readShownPage(quiet: false)
                // "-seekTo 280": a place far into a long page, for the tests of
                // what becomes of it over a restart.
                let to = demo.integer(forKey: "seekTo")
                narrator.seek(to: to > 0 ? to : 6, by: "a test")
            }
        }
        #endif
    }

    // MARK: - Settings that change the page

    func applyPageSettings() {
        page.apply(readerMode: store.readerMode, forceDark: store.forceDarkWeb, zoom: store.textZoom)
    }

    func toggleReaderMode() {
        store.readerMode.toggle()
        applyPageSettings()
        // The sentence set is the page as read in that mode: build it again.
        if narrator.isReading(page.url) && !narrator.isPlaying { Task { await readShownPage(quiet: true) } }
    }

    func toggleFollowAlong() {
        store.followAlong.toggle()
        if store.followAlong { highlightCurrent() } else { page.clearHighlight() }
    }

    func changeTextZoom(by step: Int) {
        store.textZoom = min(max(store.textZoom + step, minTextZoom), maxTextZoom)
        applyPageSettings()
    }

    // MARK: - Navigation

    func open(_ typed: String) {
        let url = resolveAddressInput(typed)
        guard !url.isEmpty else { return }
        page.load(url)
    }

    func goHome() { page.load(store.homeOrManual) }

    func goUp() {
        if let parent = parentFolderUrl(page.url) { page.load(parent) }
    }

    var canGoUp: Bool { parentFolderUrl(page.url) != nil }

    /// A link from outside: pagevox://open?url=…, or pagevox:https://….
    func openExternal(_ link: URL) {
        let s = link.absoluteString
        if let c = URLComponents(url: link, resolvingAgainstBaseURL: false),
           let target = c.queryItems?.first(where: { $0.name == "url" })?.value, isWebUrl(target) {
            page.load(target)
        } else if let r = s.range(of: "http"), isWebUrl(String(s[r.lowerBound...])) {
            page.load(String(s[r.lowerBound...]))
        }
    }

    private func pageCommitted(_ url: String) {
        if let following, normalizeForCompare(following) == normalizeForCompare(url) {
            // The chapter reading moved on to: it already has its sentences.
            self.following = nil
            store.addHistory(url: url, title: narrator.title)
            return
        }
        store.addHistory(url: url, title: page.title)
        // Leaving a page mid-read stops the reading; its place is kept.
        if narrator.isPlaying && !narrator.isReading(url) { narrator.stop() }
    }

    private func pageFinished(_ url: String) {
        // First, since the page asked for can be one the narrator already holds.
        if let wanted = readWhenLoaded, Date().timeIntervalSince(wanted.at) < 90,
           normalizeForCompare(wanted.url) == normalizeForCompare(url)
            || normalizeForCompare(wanted.from) != normalizeForCompare(url) {
            readWhenLoaded = nil
            Task { await startReading() }
        } else if narrator.isReading(url) {
            highlightCurrent()
        } else if !narrator.isPlaying, wantsTextNow(of: url) {
            // The place preview: a page with a saved position shows and highlights
            // it before Play, as on Android. Same state as Play then pause. The
            // two-sided layout wants every page's text, to show it beside the page.
            Task { await readShownPage(quiet: true) }
        }
    }

    private func wantsTextNow(of url: String) -> Bool {
        if isWide && !paneHidden && (isWebUrl(url) || isManualUrl(url)) { return true }
        return (store.page(for: url)?.position ?? 0) > 0
    }

    /// The layout changed between one-sided and two-sided (the phone was opened or
    /// closed, or the side was hidden or shown). Opened on a page that hasn't been
    /// read yet, the text side would be empty: read it now.
    func layoutChanged(wide: Bool, screen: CGSize) {
        isWide = wide
        // In Settings' diagnostics: which layout a pose of the phone gets, and why.
        let seen = "Screen \(Int(screen.width)) x \(Int(screen.height)): \(wide ? "two sides" : "one side")"
        if seen != lastLayout {
            lastLayout = seen
            narrator.note(seen)
        }
        // What was a sheet on the closed phone is a tab of the second side.
        if wide, showLibrary || showContents {
            paneTab = showLibrary ? .library : .contents
            paneHidden = false
            showLibrary = false
            showContents = false
        }
        guard wide, !paneHidden, !narrator.isPlaying, !page.url.isEmpty, !page.isLoading,
              !narrator.isReading(page.url) || !narrator.hasPage else { return }
        Task { await readShownPage(quiet: true) }
    }

    private var isReadingShownPage: Bool { narrator.isReading(page.url) }

    /// A page from a Shortcut: open it and read it aloud.
    func openAndRead(_ url: String) {
        // The manual too, from the library: any address that names it is loaded
        // as the bundled one (PageController.load), never as the file it says.
        guard isWebUrl(url) || isManualUrl(url) else { return }
        if narrator.isReading(url) && narrator.hasPage && isReadingShownPage {
            Task { await startReading() }
            return
        }
        if narrator.isPlaying { narrator.stop() }
        readWhenLoaded = (url, page.url, Date())
        page.load(url)
    }

    private func follow(_ url: String) {
        narrator.followedAdvance()
        following = url
        page.load(url)
    }

    // MARK: - Reading

    /// The play button.
    func togglePlay() {
        if narrator.isPlaying { return narrator.pause() }
        Task { await startReading() }
    }

    /// Reads on from the saved place, loading the page's text first if need be.
    /// Also what "Continue reading" from the Action button or Siri runs, which
    /// can be in a just-started app whose last page is still loading. False when
    /// there was nothing to read.
    @discardableResult
    func startReading() async -> Bool {
        if narrator.isPlaying { return true }
        // Only for an app that has just started: on a page that is merely still
        // loading its pictures, Play must not wait (reading it settles for itself).
        var waited = 0
        while page.url.isEmpty && waited < 100 {
            try? await Task.sleep(nanoseconds: 150_000_000)
            waited += 1
        }
        if !narrator.isReading(page.url) || !narrator.hasPage {
            guard await readShownPage(quiet: false) else { return false }
        } else {
            await rereadIfGrown()
        }
        narrator.play(resume: true)
        return true
    }

    /// Before Play on a page whose text was read earlier (the place preview, or the
    /// text side of the two-sided layout, both right after loading): if the page
    /// now holds clearly more text, read it again. A page can pass for settled
    /// while its scripts have yet to put most of it in place, and Play would then
    /// read the stub for good. The place is kept: it is saved with its sentence's
    /// text and found again by it.
    ///
    /// Any change at all is enough when the saved place was not found in the
    /// text as it was read (Narrator.placeGuessed). The sentence it stood on may
    /// be among what has arrived since, and reading on from the guess instead
    /// saves the guess over the real place: minutes of a chapter back, for a page
    /// that came in a tenth short (1.9).
    private func rereadIfGrown() async {
        let url = page.url
        guard !page.navigationPending, !busy, let now = await page.extractNow(),
              page.url == url, narrator.isReading(url), !narrator.isPlaying else { return }
        let grown = now.chars > narrator.sourceChars + narrator.sourceChars / 5 + 200
        guard grown || (narrator.placeGuessed && now.chars != narrator.sourceChars) else { return }
        narrator.note("The page's text is not what it was when it was read (\(narrator.sourceChars) to \(now.chars) characters): read again")
        narrator.setPage(url: url, title: page.title, extraction: now)
        highlightCurrent()
    }

    /// Reads the shown page's text into the narrator. [quiet] is the place
    /// preview: never while reading is going on, since that would make the voice
    /// read another page.
    @discardableResult
    private func readShownPage(quiet: Bool) async -> Bool {
        guard !busy else { return false }
        if quiet && narrator.isPlaying { return false }
        // Text is only read from a settled, committed page.
        var waited = 0
        while page.navigationPending && waited < 100 {
            try? await Task.sleep(nanoseconds: 150_000_000)
            waited += 1
        }
        busy = !quiet
        defer { busy = false }
        let url = page.url
        guard let ex = await page.extractWhenSettled(), !ex.texts.isEmpty, page.url == url else {
            if !quiet { narrator.note("No text to read on this page") }
            return false
        }
        if quiet && narrator.isPlaying { return false }
        narrator.setPage(url: url, title: page.title, extraction: ex)
        highlightCurrent()
        return true
    }

    /// Tap to read: from the tapped sentence. A tap that matches no sentence
    /// does nothing; it must never fall back to the top of the page.
    private func tapped(_ text: String) {
        Task {
            if !narrator.isReading(page.url) || !narrator.hasPage {
                guard await readShownPage(quiet: false) else { return }
            }
            let i = findSentenceIndex(text, in: narrator.display)
            if i >= 0 { narrator.play(from: i, by: "a tap on the page") }
        }
    }

    private func highlightCurrent() {
        guard appActive, store.followAlong, narrator.hasPage, narrator.isReading(page.url),
              !page.navigationPending, narrator.index < narrator.display.count else { return }
        page.highlight(narrator.display[narrator.index])
    }

    func sceneChanged(_ phase: ScenePhase) {
        let active = phase == .active
        appActive = active
        // In the log: what happened to the reading place is asked about "after
        // a while away", and these two lines say when that was.
        if (phase == .background) != inBackground {
            narrator.note(phase == .background ? "App left the screen" : "App back on the screen")
        }
        inBackground = phase == .background
        if !active {
            // Also on the way back to the screen (background, inactive, active):
            // a save looks first for cookies that WebKit dropped while the app
            // was away, and puts them back.
            SessionCookies.shared.saveNow()
            store.flush()
            page.saveHistory()
        }
        if !inBackground && redrawOwed {
            redrawOwed = false
            objectWillChange.send()
        }
        if active {
            page.updateColors()
            highlightCurrent()
        }
    }

    /// The store, the narrator or the page changed: the views drawn from this
    /// model are told. Not while the app is off the screen: with the phone locked
    /// that was every view worked out again at every sentence, all night, for
    /// nobody. They are told once when the app comes back.
    private func partChanged() {
        if inBackground {
            redrawOwed = true
        } else {
            objectWillChange.send()
        }
    }

    /// The slider's.
    func seek(to i: Int) { narrator.seek(to: i, by: "the slider") }

    // MARK: - Bookmarks

    var isBookmarked: Bool { store.isBookmarked(page.url) }

    func toggleBookmark() {
        store.toggleBookmark(url: page.url, title: readableTitle(page.title, url: page.url))
    }
}

/// What the side beside the page shows on a wide screen.
enum PaneTab: Hashable {
    /// The text being read, in large type.
    case text
    case contents
    case library
}

/// The sentence a tap landed in: the Android app's MainViewModel.findSentenceIndex.
/// A long leading probe of the tapped text is the most unique; shorter ones
/// still match near a sentence's end, where a long one runs into the next.
func findSentenceIndex(_ tapped: String, in sentences: [String]) -> Int {
    func normalize(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
    let clicked = normalize(tapped)
    guard !sentences.isEmpty, !clicked.isEmpty else { return -1 }
    let normalized = sentences.map(normalize)
    let probes = [48, 30, 18, 10]
    for n in probes where clicked.count >= n {
        let probe = String(clicked.prefix(n))
        if let hit = normalized.firstIndex(where: { $0.range(of: probe, options: .caseInsensitive) != nil }) {
            return hit
        }
    }
    // The tapped text runs on across a sentence join.
    var joined = ""
    var starts: [Int] = []
    for s in normalized {
        starts.append(joined.count)
        joined += s.lowercased() + " "
    }
    for n in probes where clicked.count >= n {
        if let r = joined.range(of: String(clicked.prefix(n)).lowercased()) {
            let at = joined.distance(from: joined.startIndex, to: r.lowerBound)
            return starts.lastIndex { $0 <= at } ?? -1
        }
    }
    if let whole = normalized.firstIndex(where: { $0.range(of: clicked, options: .caseInsensitive) != nil }) {
        return whole
    }
    let head = String(clicked.prefix(18)).lowercased()
    return normalized.firstIndex { $0.lowercased().hasPrefix(head) } ?? -1
}

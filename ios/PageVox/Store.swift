import Foundation
import PageVoxCore
import SwiftUI

/// A page in history or bookmarks, with its own reading position. Same fields as
/// the Android app's WebPage, so a backup moves between the two apps.
struct WebPage: Identifiable, Equatable, Hashable {
    var url: String
    var title: String
    var position: Int = 0
    var sentenceCount: Int = 0
    /// Estimated reading time left at 1× speed; divide by the rate to show.
    var remainingMs: Int64 = 0
    /// The start of the sentence at [position], which finds it again after the
    /// page changes (see ReadingPlace.kt).
    var anchor: String = ""
    /// The next chapter's address as the page itself linked to it when it was read,
    /// "none" when it had no such link, empty when the page hasn't been read by
    /// this version. For the series shelf; the Android app has no such field and
    /// skips it in a backup.
    var next: String = ""
    /// Read to its end at least once.
    var done: Bool = false

    var id: String { url }

    /// Started but not finished: the library's Continue listening shelf.
    var isUnfinished: Bool { sentenceCount > 0 && position > 0 && position < sentenceCount - 1 }
    /// Read to its end and not being read again. A page that reading moved on
    /// from by itself stays at its last sentence, which says the same of pages
    /// read before [done] was kept.
    var isFinished: Bool { !isUnfinished && (done || (sentenceCount > 1 && position >= sentenceCount - 1)) }
}

/// One entry of the pronunciation list: a word or a name, and what the voice is to
/// say in its place (Pronunciation.kt has the matching rules).
struct Pronunciation: Identifiable, Equatable {
    var id = UUID()
    var word: String
    var sayAs: String
}

let speechRatePresets: [Double] = [0.8, 1.0, 1.25, 1.5, 2.0]
let minTextZoom = 50
let maxTextZoom = 300
let textZoomStep = 10
let historyLimit = 100

/// Settings, history, bookmarks and the last reading position, kept in
/// UserDefaults. The Android app's SettingsRepository, minus DataStore.
@MainActor
final class Store: ObservableObject {
    private let defaults = UserDefaults.standard

    @Published var homeUrl: String { didSet { defaults.set(homeUrl, forKey: "homeUrl") } }
    @Published var forceDarkWeb: Bool { didSet { defaults.set(forceDarkWeb, forKey: "forceDarkWeb") } }
    @Published var textZoom: Int { didSet { defaults.set(textZoom, forKey: "textZoom") } }
    @Published var speechRate: Double { didSet { defaults.set(speechRate, forKey: "speechRate") } }
    @Published var readerMode: Bool { didSet { defaults.set(readerMode, forKey: "readerMode") } }
    @Published var followAlong: Bool { didSet { defaults.set(followAlong, forKey: "followAlong") } }
    /// An AVSpeechSynthesisVoice identifier; empty for the page's language.
    @Published var selectedVoice: String { didSet { defaults.set(selectedVoice, forKey: "selectedVoice") } }
    @Published var continueToNextFile: Bool {
        didSet { defaults.set(continueToNextFile, forKey: "continueToNextFile") }
    }
    /// Show only the app's name where the system shows what is playing: the lock
    /// screen, Control Center, a car's display, a watch.
    @Published var hideNowPlaying: Bool { didSet { defaults.set(hideNowPlaying, forKey: "hideNowPlaying") } }

    /// The user's "say this as that" list.
    @Published var pronunciations: [Pronunciation] { didSet { savePronunciations() } }

    @Published private(set) var history: [WebPage] {
        didSet {
            if savingLater {
                historyUnsaved = true
            } else {
                historyUnsaved = false
                save(history, as: "history")
            }
        }
    }
    // While reading goes on, the position changes at every sentence, every few
    // seconds for hours. Writing the whole library to the phone's storage each
    // time kept the storage awake for nothing: those writes are gathered and made
    // at most every quarter of a minute (flush), and at once whenever reading
    // stops, pauses or the app leaves the screen. Everything else is written as it
    // happens.
    private var savingLater = false
    private var historyUnsaved = false
    private var unsavedSpokenAt: Date?
    private var flushTask: Task<Void, Never>?
    private var seriesCache: (key: [String], shelf: [SeriesShape])?
    @Published private(set) var bookmarks: [WebPage] { didSet { save(bookmarks, as: "bookmarks") } }

    private(set) var lastUrl: String {
        get { defaults.string(forKey: "lastUrl") ?? "" }
        set { defaults.set(newValue, forKey: "lastUrl") }
    }
    /// When a sentence last started or reading last paused, for the rewind after
    /// a long break.
    var lastSpokenAt: Date? {
        get { unsavedSpokenAt ?? (defaults.object(forKey: "lastSpokenAt") as? Date) }
        set {
            unsavedSpokenAt = nil
            defaults.set(newValue, forKey: "lastSpokenAt")
        }
    }

    init() {
        let d = UserDefaults.standard
        homeUrl = d.string(forKey: "homeUrl") ?? ""
        forceDarkWeb = d.bool(forKey: "forceDarkWeb")
        textZoom = (d.object(forKey: "textZoom") as? Int) ?? 100
        speechRate = (d.object(forKey: "speechRate") as? Double) ?? 1.0
        readerMode = d.bool(forKey: "readerMode")
        followAlong = (d.object(forKey: "followAlong") as? Bool) ?? true
        selectedVoice = d.string(forKey: "selectedVoice") ?? ""
        // On by default, as on Android: a folder of chapter files is what it's for.
        continueToNextFile = (d.object(forKey: "continueToNextFile") as? Bool) ?? true
        hideNowPlaying = d.bool(forKey: "hideNowPlaying")
        pronunciations = Store.pronunciations(from: d.array(forKey: "pronunciations"))
        history = Store.load("history")
        bookmarks = Store.load("bookmarks")
        #if DEBUG
        // For the pictures (ios/tools/pictures.sh, "-demo YES"): a library with two
        // stories in parts and a pronunciation list, which nothing on the build
        // machine could otherwise put there.
        if d.bool(forKey: "demo") {
            func part(_ url: String, _ title: String, at position: Int = 0, done: Bool = false, next: String = "") -> WebPage {
                WebPage(url: url, title: title, position: position, sentenceCount: 240,
                        remainingMs: Int64(240 - position) * 4200, anchor: "", next: next, done: done)
            }
            let road = "https://stories.example.com/the-long-road/chapter-"
            let lights = "https://archive.example.org/tales/harbour-lights-"
            let demo = [
                part(road + "7", "The Long Road - Chapter 7", at: 96, next: road + "8"),
                part(lights + "3.txt", "harbour-lights-3.txt", done: true),
                part(road + "6", "The Long Road - Chapter 6", done: true, next: road + "7"),
                part(lights + "2.txt", "harbour-lights-2.txt", done: true),
                part(road + "5", "The Long Road - Chapter 5", done: true, next: road + "6"),
                part(lights + "1.txt", "harbour-lights-1.txt", done: true),
            ]
            history = demo + history.filter { page in !demo.contains { $0.url == page.url } }
            pronunciations = [Pronunciation(word: "pagevox", sayAs: "page vox"),
                              Pronunciation(word: "Siobhán", sayAs: "Shiv-awn"),
                              Pronunciation(word: "GIF", sayAs: "jif")]
        }
        #endif
    }

    /// The page to open at launch: the last one, else home.
    var startUrl: String { lastUrl.isEmpty ? homeOrManual : lastUrl }
    /// Home, or the bundled manual in the interface language when none is set.
    var homeOrManual: String { homeUrl.isEmpty || isManualUrl(homeUrl) ? manualUrl() : homeUrl }
    var continueListening: [WebPage] { history.filter(\.isUnfinished) }

    func page(for url: String) -> WebPage? {
        let key = normalizeForCompare(url)
        return history.first { normalizeForCompare($0.url) == key }
    }

    func isBookmarked(_ url: String) -> Bool { bookmarks.contains { $0.url == url } }

    // MARK: - History

    /// Moves [url] to the top of history. A revisit keeps the known title and
    /// the saved position, as on Android.
    func addHistory(url: String, title: String) {
        guard isWebUrl(url) || isManualUrl(url) else { return }
        lastUrl = url
        let key = normalizeForCompare(url)
        let old = history.first { normalizeForCompare($0.url) == key }
        var merged = old ?? WebPage(url: url, title: title)
        merged.url = url
        if !(title.isEmpty || title == url) || old == nil { merged.title = title.isEmpty ? url : title }
        history = Array(([merged] + history.filter { normalizeForCompare($0.url) != key }).prefix(historyLimit))
    }

    func updateTitle(url: String, title: String) {
        guard !title.isEmpty, let i = history.firstIndex(where: { $0.url == url }),
              history[i].title != title else { return }
        history[i].title = title
    }

    /// The reading position on [url]'s history entry. Runs at every sentence, so
    /// it only writes when something changed. Zero counts (nothing extracted
    /// yet) don't overwrite good ones.
    ///
    /// [spokenAt] is set while reading is going on: then nothing is written to the
    /// phone's storage here, only within a quarter of a minute (see [flush]).
    func updateReadingPosition(url: String, index: Int, sentenceCount: Int,
                               remainingMs: Int64, anchor: String, spokenAt: Date?) {
        let later = spokenAt != nil
        if let spokenAt {
            unsavedSpokenAt = spokenAt
            scheduleFlush()
        }
        let key = normalizeForCompare(url)
        guard let i = history.firstIndex(where: { normalizeForCompare($0.url) == key }) else { return }
        var p = history[i]
        p.position = index
        if sentenceCount > 0 { p.sentenceCount = sentenceCount }
        if sentenceCount > 0 { p.remainingMs = remainingMs }
        p.anchor = anchor
        guard p != history[i] else { return }
        savingLater = later
        history[i] = p
        savingLater = false
        if later { scheduleFlush() }
    }

    /// Writes what [updateReadingPosition] has been holding back. Called when
    /// reading pauses, stops or ends, and when the app leaves the screen or is
    /// about to be closed.
    func flush() {
        flushTask?.cancel()
        flushTask = nil
        if historyUnsaved {
            historyUnsaved = false
            save(history, as: "history")
        }
        if let at = unsavedSpokenAt {
            unsavedSpokenAt = nil
            defaults.set(at, forKey: "lastSpokenAt")
        }
    }

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// What the page linked to as its next chapter when it was read, or nil for none.
    func setNext(url: String, next: String?) {
        let key = normalizeForCompare(url)
        guard let i = history.firstIndex(where: { normalizeForCompare($0.url) == key }) else { return }
        let value = next ?? "none"
        if history[i].next != value { history[i].next = value }
    }

    /// The page at [url] was read to its end.
    func markDone(url: String) {
        let key = normalizeForCompare(url)
        guard let i = history.firstIndex(where: { normalizeForCompare($0.url) == key }), !history[i].done else { return }
        history[i].done = true
    }

    func removeHistory(_ page: WebPage) { history.removeAll { $0.url == page.url } }
    func clearHistory() { history = [] }

    // MARK: - Series

    /// The stories in history that were read in parts, the one read last first.
    /// Which pages belong together is decided from their addresses (Series.kt) and
    /// only changes when history gains or loses a page, so that much is kept
    /// between calls: the library is redrawn at every sentence while it is open.
    var series: [Series] {
        let key = history.map { $0.url + "\n" + $0.title }
        if seriesCache?.key != key {
            let urls = history.map(\.url)
            let shelf = TextCore.shared.series(urls: urls).map { group -> SeriesShape in
                let members = group.members.map { $0.intValue }
                return SeriesShape(key: group.key, members: members, numbers: group.numbers.map { $0.intValue },
                                   title: Store.readable(TextCore.shared.seriesTitle(titles: members.map { history[$0].title })))
            }
            seriesCache = (key, shelf)
        }
        return (seriesCache?.shelf ?? []).compactMap { shape -> Series? in
            guard shape.members.allSatisfy({ $0 < history.count }), let newest = shape.members.min() else { return nil }
            let parts = zip(shape.members, shape.numbers).map { Series.Part(page: history[$0], number: $1) }
            guard let current = parts.first(where: { $0.page.url == history[newest].url }) else { return nil }
            return Series(id: shape.key, title: shape.title, parts: parts, current: current)
        }
    }

    /// "harbour-lights" as "Harbour lights": a story whose parts are text files
    /// has only their names to go by. A title with a space in it is one a person
    /// wrote, and is left as it is.
    static func readable(_ title: String) -> String {
        guard !title.contains(" "), title.contains("-") || title.contains("_") else { return title }
        let spaced = title.replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespaces)
        if spaced.isEmpty { return title }
        return spaced.prefix(1).uppercased() + String(spaced.dropFirst())
    }

    // MARK: - Bookmarks

    func toggleBookmark(url: String, title: String) {
        if isBookmarked(url) {
            bookmarks.removeAll { $0.url == url }
        } else {
            bookmarks.insert(WebPage(url: url, title: title.isEmpty ? url : title), at: 0)
        }
    }

    func removeBookmark(_ page: WebPage) { bookmarks.removeAll { $0.url == page.url } }

    // MARK: - Backup (the Android app's LibraryBackup.kt format)

    struct Backup {
        var settings: [String: Any]
        var history: [WebPage]
        var bookmarks: [WebPage]
    }

    func exportBackup() -> Data {
        var settings: [String: Any] = [
            "forceDarkWeb": forceDarkWeb, "textZoom": textZoom, "speechRate": speechRate,
            "readerMode": readerMode, "followAlong": followAlong,
            "continueToNextFile": continueToNextFile,
            // The Android app has no such setting and skips a key it doesn't know.
            "hideNowPlaying": hideNowPlaying,
            "pronunciations": pronunciations.map { ["word": $0.word, "sayAs": $0.sayAs] },
        ]
        if !homeUrl.isEmpty { settings["homeUrl"] = homeUrl }
        if !lastUrl.isEmpty { settings["lastUrl"] = lastUrl }
        // A voice identifier means nothing to the other platform's engine; the
        // Android app ignores a voice it doesn't have.
        if !selectedVoice.isEmpty { settings["selectedVoice"] = selectedVoice }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let root: [String: Any] = [
            "format": "pagevox-backup",
            "version": 1,
            "appVersion": "iOS " + version,
            "exportedAt": ISO8601DateFormatter().string(from: Date()),
            "settings": settings,
            "history": history.map(Store.json),
            "bookmarks": bookmarks.map(Store.json),
        ]
        return (try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    /// Reads a backup file, or nil for one that isn't a PageVox backup. Values are
    /// clamped as on Android: the file is text the user could have edited.
    static func parseBackup(_ data: Data) -> Backup? {
        guard data.count <= 5 * 1024 * 1024,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              root["format"] as? String == "pagevox-backup" else { return nil }
        let settings = root["settings"] as? [String: Any] ?? [:]
        let pages = { (key: String) -> [WebPage] in
            (root[key] as? [[String: Any]] ?? []).compactMap(Store.page(from:))
        }
        return Backup(settings: settings, history: pages("history"), bookmarks: pages("bookmarks"))
    }

    /// Replaces the library with [backup]; settings missing from it stay as they are.
    func apply(_ backup: Backup) {
        let s = backup.settings
        if let v = s["homeUrl"] as? String { homeUrl = v }
        if let v = s["lastUrl"] as? String { lastUrl = v }
        if let v = s["forceDarkWeb"] as? Bool { forceDarkWeb = v }
        if let v = (s["textZoom"] as? NSNumber)?.intValue { textZoom = min(max(v, minTextZoom), maxTextZoom) }
        if let v = (s["speechRate"] as? NSNumber)?.doubleValue {
            // Android stores a Float, so 0.8 arrives as 0.800000011920929, which
            // none of the speed menu's choices would match.
            speechRate = (min(max(v, 0.5), 3.0) * 100).rounded() / 100
        }
        if let v = s["readerMode"] as? Bool { readerMode = v }
        if let v = s["followAlong"] as? Bool { followAlong = v }
        if let v = s["continueToNextFile"] as? Bool { continueToNextFile = v }
        if let v = s["hideNowPlaying"] as? Bool { hideNowPlaying = v }
        if let v = s["pronunciations"] as? [Any] { pronunciations = Store.pronunciations(from: v) }
        if let v = s["selectedVoice"] as? String { selectedVoice = Voices.isKnown(v) ? v : "" }
        history = Array(backup.history.prefix(historyLimit))
        bookmarks = backup.bookmarks
    }

    // The page encoding of pageToJson/pageFromJson: "total" is the sentence count.
    private static func json(_ p: WebPage) -> [String: Any] {
        var o: [String: Any] = ["url": p.url, "title": p.title, "position": p.position, "total": p.sentenceCount,
                                "remainingMs": p.remainingMs, "anchor": p.anchor]
        // The iPhone app's own two; left out when they say nothing.
        if !p.next.isEmpty { o["next"] = p.next }
        if p.done { o["done"] = true }
        return o
    }

    private static func page(from o: [String: Any]) -> WebPage? {
        guard let url = (o["url"] as? String)?.trimmingCharacters(in: .whitespaces), !url.isEmpty else { return nil }
        let title = (o["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? url
        return WebPage(
            url: url, title: title,
            position: max(0, (o["position"] as? NSNumber)?.intValue ?? 0),
            sentenceCount: max(0, (o["total"] as? NSNumber)?.intValue ?? 0),
            remainingMs: max(0, (o["remainingMs"] as? NSNumber)?.int64Value ?? 0),
            anchor: String((o["anchor"] as? String ?? "").prefix(60)),
            next: nextLink(o["next"] as? String ?? ""),
            done: o["done"] as? Bool ?? false)
    }

    /// A stored next-chapter link: a web address of sane length, or "none".
    private static func nextLink(_ s: String) -> String {
        s == "none" || (s.count <= 2048 && isWebUrl(s)) ? s : ""
    }

    /// The pronunciation list from settings or a backup: text someone could have
    /// edited, so it is cut to size.
    private static func pronunciations(from list: [Any]?) -> [Pronunciation] {
        (list ?? []).prefix(500).compactMap { item -> Pronunciation? in
            guard let o = item as? [String: Any], let word = o["word"] as? String, !word.isEmpty else { return nil }
            return Pronunciation(word: String(word.prefix(200)), sayAs: String((o["sayAs"] as? String ?? "").prefix(200)))
        }
    }

    private func savePronunciations() {
        defaults.set(pronunciations.map { ["word": $0.word, "sayAs": $0.sayAs] }, forKey: "pronunciations")
    }

    private func save(_ pages: [WebPage], as key: String) {
        if let data = try? JSONSerialization.data(withJSONObject: pages.map(Store.json)) {
            defaults.set(data, forKey: key)
        }
    }

    private static func load(_ key: String) -> [WebPage] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return list.compactMap(page(from:))
    }
}

// MARK: - Series

/// A story read in parts: pages of history whose addresses differ only in a part's
/// number, or text files of one folder.
struct Series: Identifiable {
    struct Part: Identifiable {
        let page: WebPage
        /// The part's number from its address, or -1 for a text file without one.
        let number: Int
        var id: String { page.url }
    }

    let id: String
    let title: String
    /// In reading order.
    let parts: [Part]
    /// The part to go on with: the one that was open last.
    let current: Part

    /// The current part has been read to its end and isn't being read again.
    var currentIsDone: Bool { current.page.isFinished }

    /// Where reading goes on once the current part is done: the next chapter as
    /// the page itself linked to it, or the address with the part's number one up.
    /// Nil when the page had no next chapter to link to: the story is over.
    var nextUrl: String? {
        let linked = current.page.next
        if isWebUrl(linked) { return linked }
        if linked == "none" && !isTextDocument(current.page.url) { return nil }
        let bumped = TextCore.shared.seriesPlace(url: current.page.url)?.nextUrl ?? ""
        return bumped.isEmpty ? nil : bumped
    }

    /// The number of the part [nextUrl] leads to, when its address has one.
    var nextNumber: Int? {
        guard let next = nextUrl, let place = TextCore.shared.seriesPlace(url: next), place.number >= 0 else { return nil }
        return Int(place.number)
    }
}

/// What makes up a series, by position in history: kept between redraws.
struct SeriesShape {
    let key: String
    let members: [Int]
    let numbers: [Int]
    let title: String
}

// MARK: - The bundled manual

/// The user manual is the Android app's own (app/src/main/assets), bundled as is:
/// the default home page and a demo of the reader, in the interface language.
func manualUrl() -> String {
    let lang = Bundle.main.preferredLocalizations.first?.prefix(2).lowercased() ?? "en"
    let name = ["fi", "sv", "de", "fr"].contains(lang) ? "manual-\(lang)" : "manual"
    return Bundle.main.url(forResource: name, withExtension: "html")?.absoluteString ?? "about:blank"
}

/// Any language's manual. The app's bundle path changes with every install, so a
/// stored manual address is matched by name and re-resolved, never loaded as is.
func isManualUrl(_ url: String) -> Bool {
    url.hasPrefix("file://") && (url.hasSuffix("/manual.html") || url.range(of: #"/manual-[a-z]{2}\.html$"#,
                                                                             options: .regularExpression) != nil)
}

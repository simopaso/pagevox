import Foundation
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

    var id: String { url }

    /// Started but not finished: the library's Continue listening shelf.
    var isUnfinished: Bool { sentenceCount > 0 && position > 0 && position < sentenceCount - 1 }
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

    @Published private(set) var history: [WebPage] { didSet { save(history, as: "history") } }
    @Published private(set) var bookmarks: [WebPage] { didSet { save(bookmarks, as: "bookmarks") } }

    private(set) var lastUrl: String {
        get { defaults.string(forKey: "lastUrl") ?? "" }
        set { defaults.set(newValue, forKey: "lastUrl") }
    }
    /// When a sentence last started or reading last paused, for the rewind after
    /// a long break.
    var lastSpokenAt: Date? {
        get { defaults.object(forKey: "lastSpokenAt") as? Date }
        set { defaults.set(newValue, forKey: "lastSpokenAt") }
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
        history = Store.load("history")
        bookmarks = Store.load("bookmarks")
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
    func updateReadingPosition(url: String, index: Int, sentenceCount: Int,
                               remainingMs: Int64, anchor: String, spokenAt: Date?) {
        if let spokenAt { lastSpokenAt = spokenAt }
        let key = normalizeForCompare(url)
        guard let i = history.firstIndex(where: { normalizeForCompare($0.url) == key }) else { return }
        var p = history[i]
        p.position = index
        if sentenceCount > 0 { p.sentenceCount = sentenceCount }
        if sentenceCount > 0 { p.remainingMs = remainingMs }
        p.anchor = anchor
        if p != history[i] { history[i] = p }
    }

    func removeHistory(_ page: WebPage) { history.removeAll { $0.url == page.url } }
    func clearHistory() { history = [] }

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
        if let v = s["selectedVoice"] as? String { selectedVoice = Voices.isKnown(v) ? v : "" }
        history = Array(backup.history.prefix(historyLimit))
        bookmarks = backup.bookmarks
    }

    // The page encoding of pageToJson/pageFromJson: "total" is the sentence count.
    private static func json(_ p: WebPage) -> [String: Any] {
        ["url": p.url, "title": p.title, "position": p.position, "total": p.sentenceCount,
         "remainingMs": p.remainingMs, "anchor": p.anchor]
    }

    private static func page(from o: [String: Any]) -> WebPage? {
        guard let url = (o["url"] as? String)?.trimmingCharacters(in: .whitespaces), !url.isEmpty else { return nil }
        let title = (o["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? url
        return WebPage(
            url: url, title: title,
            position: max(0, (o["position"] as? NSNumber)?.intValue ?? 0),
            sentenceCount: max(0, (o["total"] as? NSNumber)?.intValue ?? 0),
            remainingMs: max(0, (o["remainingMs"] as? NSNumber)?.int64Value ?? 0),
            anchor: String((o["anchor"] as? String ?? "").prefix(60)))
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

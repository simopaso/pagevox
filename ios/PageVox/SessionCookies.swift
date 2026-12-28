import Foundation
import WebKit

/// Keeps the cookies that have no expiry date over the app's restarts.
///
/// A site that asks something once (an age check, a consent, often a sign-in)
/// tends to remember the answer in a "session" cookie: one with no date, meant
/// to last until the browser is closed. A desktop browser is closed when its
/// user says so. An iPhone app is closed whenever iOS wants the memory back, and
/// every time it is updated, and WebKit drops those cookies each time: the site
/// asked again after any longer break. Android's web view writes them to disk
/// with the dated ones, so the Android app never showed it.
///
/// So the same is done here by hand: every change to the cookies writes the
/// dateless ones to a file, and they are put back before the first page loads.
/// "Clear site data" in Settings forgets them with everything else.
@MainActor
final class SessionCookies: NSObject, WKHTTPCookieStoreObserver {
    static let shared = SessionCookies()

    private struct Saved: Codable {
        var name: String
        var value: String
        var domain: String
        var path: String
        var secure: Bool
        var httpOnly: Bool
        var sameSite: String?
    }

    /// Counts only, never a cookie's name or site: the log is something the
    /// user copies out of the app.
    var onLog: ((String) -> Void)?

    private let cookies = WKWebsiteDataStore.default().httpCookieStore
    /// Nothing is written before the file has been read: at launch WebKit has no
    /// dateless cookies at all, and a save then would empty the file.
    private var restored = false
    private var started = false
    private var waiting: (@MainActor () -> Void)?
    private var pending: Task<Void, Never>?
    private var written: Data?

    private static var file: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return folder.appendingPathComponent("session-cookies.json")
    }

    /// Puts the saved cookies back, then calls [done], once. WebKit's cookie
    /// store has been known not to answer before a web view has done anything,
    /// so the first page waits three seconds for it at most.
    func restore(then done: @escaping @MainActor () -> Void) {
        guard !started else { return done() }
        started = true
        waiting = done
        Task { @MainActor in
            await SessionCookies.shared.putBack()
            SessionCookies.shared.finish()
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            SessionCookies.shared.finish()
        }
    }

    private func finish() {
        let done = waiting
        waiting = nil
        done?()
    }

    private func putBack() async {
        let saved = (try? Data(contentsOf: Self.file))
            .flatMap { try? JSONDecoder().decode([Saved].self, from: $0) } ?? []
        var count = 0
        if !saved.isEmpty {
            // A cookie WebKit kept itself is the newer one: the site gave it a
            // date after the file was written.
            let kept = Set(await cookies.allCookies().map { Self.key($0.name, $0.domain, $0.path) })
            for s in saved where !kept.contains(Self.key(s.name, s.domain, s.path)) {
                guard let cookie = Self.cookie(from: s) else { continue }
                await cookies.setCookie(cookie)
                count += 1
            }
        }
        restored = true
        cookies.add(self)
        onLog?("Session cookies: \(count) put back")
    }

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor in SessionCookies.shared.saveSoon() }
    }

    /// A page sets its cookies in a burst; one write a second after the last.
    func saveSoon() {
        guard restored else { return }
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if Task.isCancelled { return }
            await SessionCookies.shared.save()
        }
    }

    /// At once: the app is leaving the screen and may not get another second.
    func saveNow() {
        guard restored else { return }
        pending?.cancel()
        pending = Task { @MainActor in await SessionCookies.shared.save() }
    }

    private func save() async {
        guard restored else { return }
        let all = await cookies.allCookies()
        let saved = all.filter { $0.isSessionOnly }
            .map {
                Saved(name: $0.name, value: $0.value, domain: $0.domain, path: $0.path,
                      secure: $0.isSecure, httpOnly: $0.isHTTPOnly, sameSite: $0.sameSitePolicy?.rawValue)
            }
            .sorted { Self.key($0.name, $0.domain, $0.path) < Self.key($1.name, $1.domain, $1.path) }
        guard let data = try? JSONEncoder().encode(saved), data != written else { return }
        var file = Self.file
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        // Readable with the phone locked, once it has been unlocked since it was
        // switched on: a headphone button can start the app from the lock screen.
        guard (try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil
        else { return }
        // Sign-ins don't belong in a backup of the phone.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
        if written == nil || saved.count != lastCount { onLog?("Session cookies: \(saved.count) saved") }
        written = data
        lastCount = saved.count
    }

    private var lastCount = -1

    /// With "Clear site data": the file goes too, or the next launch would bring
    /// back what was just cleared.
    func forget() {
        pending?.cancel()
        try? FileManager.default.removeItem(at: Self.file)
        written = nil
        lastCount = -1
    }

    private static func key(_ name: String, _ domain: String, _ path: String) -> String {
        domain + "\t" + path + "\t" + name
    }

    private static func cookie(from s: Saved) -> HTTPCookie? {
        var p: [HTTPCookiePropertyKey: Any] = [
            .name: s.name, .value: s.value, .domain: s.domain, .path: s.path,
            // No date again: it stays a session cookie, and is saved again.
            .discard: "TRUE",
        ]
        if s.secure { p[.secure] = "TRUE" }
        // Not among the documented keys, but the one Foundation reads.
        if s.httpOnly { p[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        if let policy = s.sameSite { p[.sameSitePolicy] = policy }
        return HTTPCookie(properties: p)
    }
}

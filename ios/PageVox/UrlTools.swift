import Foundation

// Swift versions of the Android app's UrlUtils.kt and the pure half of
// NextChapter.kt. Those use java.net.URI and android.net.Uri, so they can't be
// shared through ios/shared like the text logic; keep the rules the same.

func isWebUrl(_ url: String) -> Bool {
    guard let scheme = URLComponents(string: url.trimmingCharacters(in: .whitespaces))?.scheme?.lowercased()
    else { return false }
    return scheme == "http" || scheme == "https"
}

/// What the address bar does with typed text, Chrome-style: a scheme is kept, a
/// bare host gets https://, anything else is a search.
func resolveAddressInput(_ input: String) -> String {
    let t = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.isEmpty { return "" }
    if t.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*://"#, options: .regularExpression) != nil { return t }
    if !t.contains(" ") && t.contains(".") && !t.hasPrefix(".") && !t.hasSuffix(".") { return "https://" + t }
    var allowed = CharacterSet.urlQueryAllowed
    allowed.remove(charactersIn: "&+=?#")
    return "https://www.google.com/search?q=" + (t.addingPercentEncoding(withAllowedCharacters: allowed) ?? t)
}

/// The folder above [url]: …/a/b/file.txt -> …/a/b/, …/a/b/ -> …/a/. Nil at the
/// site root and for anything that isn't a web page.
func parentFolderUrl(_ url: String) -> String? {
    guard isWebUrl(url), let c = URLComponents(string: url), let scheme = c.scheme?.lowercased(),
          let host = c.percentEncodedHost else { return nil }
    var path = c.percentEncodedPath
    while path.hasSuffix("/") { path.removeLast() }
    if path.isEmpty { return nil }
    let parent = path.range(of: "/", options: .backwards).map { String(path[..<$0.lowerBound]) } ?? ""
    let port = c.port.map { ":\($0)" } ?? ""
    return "\(scheme)://\(host)\(port)\(parent)/"
}

/// The same page for reading-position purposes: http/https, host case, trailing
/// slash and fragment don't count.
func normalizeForCompare(_ url: String) -> String {
    // The manual is one page, wherever it is: its address changes with every
    // install, and an Android backup has it at file:///android_asset.
    if isManualUrl(url) { return "manual" }
    guard let c = URLComponents(string: url) else { return url }
    var scheme = (c.scheme ?? "").lowercased()
    if scheme == "http" { scheme = "https" }
    let host = (c.percentEncodedHost ?? "").lowercased() + (c.port.map { ":\($0)" } ?? "")
    var path = c.percentEncodedPath
    while path.hasSuffix("/") { path.removeLast() }
    let query = c.percentEncodedQuery.flatMap { $0.isEmpty ? nil : "?" + $0 } ?? ""
    return "\(scheme)://\(host)\(path)\(query)"
}

/// Same scheme, host and path, ignoring query, fragment and a trailing slash.
func samePath(_ a: String, _ b: String) -> Bool {
    func key(_ u: String) -> String? {
        guard let c = URLComponents(string: u.trimmingCharacters(in: .whitespaces)), let s = c.scheme else { return nil }
        var path = c.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        let scheme = s.lowercased() == "http" ? "https" : s.lowercased()
        return "\(scheme)://\((c.host ?? "").lowercased())\(c.port.map { ":\($0)" } ?? "")\(path)"
    }
    guard let ka = key(a) else { return false }
    return ka == key(b)
}

/// A title for the lock screen and the library. WebKit gives a plain-text file
/// no title, or its address: use the file name, else the site.
func readableTitle(_ title: String, url: String) -> String {
    let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let host = URL(string: url)?.host?.lowercased() ?? ""
    let looksLikeUrl = t.isEmpty || t == url || t.contains("://") ||
        (!host.isEmpty && [host, String(host.trimmingPrefix("www."))].contains { t.lowercased() == $0 || t.lowercased().hasPrefix($0 + "/") })
    guard looksLikeUrl else { return t }
    if let u = URL(string: url) {
        let name = u.lastPathComponent
        if !name.isEmpty && name != "/" { return name.removingPercentEncoding ?? name }
        if let h = u.host { return String(h.trimmingPrefix("www.")) }
    }
    return t.isEmpty ? url : t
}

// MARK: - Next chapter (NextChapter.kt)

private let textExtensions: Set<String> = ["txt", "text", "md"]

private func fileName(_ url: String) -> String? {
    guard let path = URLComponents(string: url.trimmingCharacters(in: .whitespaces))?.path else { return nil }
    return path.split(separator: "/").last.map(String.init)
}

private func extensionOf(_ name: String) -> String {
    guard let dot = name.lastIndex(of: ".") else { return "" }
    return String(name[name.index(after: dot)...]).lowercased()
}

/// A web URL whose file name ends in a plain-text extension.
func isTextDocument(_ url: String) -> Bool {
    isWebUrl(url) && fileName(url).map { textExtensions.contains(extensionOf($0)) } == true
}

/// A page script's next-chapter link, re-vetted, because reading will load it
/// unattended with the screen off: web URLs only, the same host, not this page.
func acceptNextUrl(page: String?, candidate: String?) -> String? {
    guard let c = candidate?.trimmingCharacters(in: .whitespaces), !c.isEmpty, c.count <= 2048,
          isWebUrl(c), let next = URLComponents(string: c), let host = next.host, !host.isEmpty,
          let page, let here = URLComponents(string: page.trimmingCharacters(in: .whitespaces)),
          host.caseInsensitiveCompare(here.host ?? "") == .orderedSame else { return nil }
    if samePath(c, page) && next.percentEncodedQuery == here.percentEncodedQuery { return nil }
    return c
}

/// "chapter-2" before "chapter-10": digit runs compare by value.
func naturalCompare(_ a: String, _ b: String) -> Int {
    func chunks(_ s: String) -> [String] {
        var out: [String] = [], cur = "", digits: Bool? = nil
        for ch in s {
            let d = ch.isASCII && ch.isNumber
            if digits != nil && d != digits { out.append(cur); cur = "" }
            cur.append(ch); digits = d
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }
    let x = chunks(a), y = chunks(b)
    for i in 0..<min(x.count, y.count) {
        let p = x[i], q = y[i]
        let cmp: Int
        if p.first!.isNumber && q.first!.isNumber {
            let pt = String(p.drop { $0 == "0" }), qt = String(q.drop { $0 == "0" })
            cmp = pt.count != qt.count ? pt.count - qt.count : (pt < qt ? -1 : (pt > qt ? 1 : 0))
        } else {
            let pl = p.lowercased(), ql = q.lowercased()
            cmp = pl < ql ? -1 : (pl > ql ? 1 : 0)
        }
        if cmp != 0 { return cmp }
    }
    return x.count - y.count
}

/// The file after [current] in a server's folder listing.
func nextFromListing(current: String, listingUrl: String, html: String) -> String? {
    guard let folder = URL(string: listingUrl), let currentName = fileName(current) else { return nil }
    let ext = extensionOf(currentName)
    let regex = try! NSRegularExpression(pattern: #"href\s*=\s*["']([^"'#?]+)"#, options: .caseInsensitive)
    var seen = Set<String>()
    var candidates: [(String, String)] = []
    for m in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
        guard let r = Range(m.range(at: 1), in: html),
              let u = URL(string: html[r].trimmingCharacters(in: .whitespaces), relativeTo: folder)?.absoluteURL,
              u.scheme?.lowercased() == folder.scheme?.lowercased(), u.host == folder.host else { continue }
        // Directly inside this folder: not the parent, not a subfolder.
        let path = u.path
        let dir = path.range(of: "/", options: .backwards).map { String(path[..<$0.upperBound]) } ?? "/"
        let folderPath = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
        guard dir == folderPath || (dir + "/") == folderPath,
              let name = fileName(u.absoluteString), extensionOf(name) == ext, seen.insert(name).inserted
        else { continue }
        candidates.append((name, u.absoluteString))
    }
    return candidates.filter { naturalCompare($0.0, currentName) > 0 }
        .min { naturalCompare($0.0, $1.0) < 0 }?.1
}

/// [url] with the last number in its file name bumped, keeping leading zeros.
func incrementedFileUrl(_ url: String) -> String? {
    guard let slash = url.lastIndex(of: "/") else { return nil }
    let tail = url[url.index(after: slash)...]
    let name = String(tail.prefix { $0 != "?" && $0 != "#" })
    let stem = name.lastIndex(of: ".").map { $0 > name.startIndex ? String(name[..<$0]) : name } ?? name
    guard let r = stem.range(of: #"\d+(?!.*\d)"#, options: .regularExpression) else { return nil }
    // Incremented as a digit string, so any length works and a zero-padded number
    // keeps its width ("09" -> "10", "007" -> "008"), as Android's padStart does.
    var digits = Array(stem[r])
    var i = digits.count - 1
    while i >= 0 && digits[i] == "9" {
        digits[i] = "0"
        i -= 1
    }
    if i >= 0 {
        digits[i] = Character(String(digits[i].wholeNumberValue! + 1))
    } else {
        digits.insert("1", at: 0)
    }
    let bumped = String(digits)
    let newStem = stem.replacingCharacters(in: r, with: bumped)
    return String(url[...slash]) + newStem + name.dropFirst(stem.count)
}

/// Fetches the text file after [current]: from the folder listing when the
/// server publishes one, else by bumping the number in its name. Cookies from
/// the web view come along, so a file behind a login works too.
func fetchNextTextFile(current: String, cookies: [HTTPCookie]) async -> (url: String, text: String)? {
    func get(_ s: String, max: Int) async -> (URL, String, Data)? {
        guard let u = URL(string: s) else { return nil }
        var req = URLRequest(url: u, timeoutInterval: 15)
        let fields = HTTPCookie.requestHeaderFields(with: cookies.filter { cookieMatches($0, u) })
        for (k, v) in fields { req.setValue(v, forHTTPHeaderField: k) }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode), data.count <= max
        else { return nil }
        return (http.url ?? u, http.value(forHTTPHeaderField: "Content-Type") ?? "", data)
    }
    var nextUrl: String?
    if let folder = URL(string: ".", relativeTo: URL(string: current))?.absoluteString,
       let listing = await get(folder, max: 2 * 1024 * 1024), listing.1.lowercased().hasPrefix("text/html") {
        // A listing is authoritative: if it has no next file, there isn't one.
        nextUrl = nextFromListing(current: current, listingUrl: listing.0.absoluteString,
                                  html: decodeText(listing.2, contentType: listing.1))
    } else {
        nextUrl = incrementedFileUrl(current)
    }
    guard let next = nextUrl, isTextDocument(next),
          let file = await get(next, max: 10 * 1024 * 1024) else { return nil }
    // Not the HTML "not found" page some hosts send with a 200.
    let type = file.1.lowercased()
    if type.hasPrefix("text/html") || type.hasPrefix("application/xhtml") { return nil }
    let text = decodeText(file.2, contentType: file.1)
    return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : (file.0.absoluteString, text)
}

private func cookieMatches(_ c: HTTPCookie, _ url: URL) -> Bool {
    guard let host = url.host?.lowercased() else { return false }
    let domain = c.domain.lowercased().trimmingPrefix(".")
    return host == domain || host.hasSuffix("." + domain)
}

/// Text from a response body: its declared charset, else UTF-8, without a BOM and
/// with \n line endings.
func decodeText(_ data: Data, contentType: String) -> String {
    var encoding = String.Encoding.utf8
    if let r = contentType.range(of: #"charset=["']?([^;"'\s]+)"#, options: [.regularExpression, .caseInsensitive]) {
        let name = contentType[r].split(separator: "=").last.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) } ?? ""
        let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        if cf != kCFStringEncodingInvalidId {
            encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        }
    }
    var text = String(data: data, encoding: encoding) ?? String(decoding: data, as: UTF8.self)
    if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
    return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
}

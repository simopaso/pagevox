import Foundation
import PageVoxCore
import WebKit

/// What the page script (extractTextJs in PageScriptSources.kt) returns.
struct Extraction: Decodable {
    var lang: String = ""
    var texts: [String] = []
    var tags: [String] = []
    var image: String = ""
    var next: String = ""

    var chars: Int { texts.reduce(0) { $0 + $1.count } }
}

/// Runs the shared page scripts in a WKWebView: the visible one, or the hidden
/// one that loads the next chapter.
@MainActor
enum PageScripting {
    static func evaluate(_ webView: WKWebView, _ script: String) async -> Any? {
        await withCheckedContinuation { (cont: CheckedContinuation<Any?, Never>) in
            webView.evaluateJavaScript(script) { result, _ in cont.resume(returning: result) }
        }
    }

    static func extract(_ webView: WKWebView, readerMode: Bool) async -> Extraction? {
        guard let json = await evaluate(webView, TextCore.shared.extractScript(readerMode: readerMode)) as? String,
              let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Extraction.self, from: data)
    }

    /// Extracts the page once its text has stopped changing: the Android app's
    /// extractWhenSettled, with the same timings. One reading isn't safe: pages
    /// stream and rewrite themselves after they report loaded, and reading too
    /// early read a handful of fragments aloud and numbered sentences wrongly,
    /// which is what saved positions are counted in. Nil only if [isActive] goes
    /// false; otherwise, at the latest after 10 s, whatever was there.
    static func extractWhenSettled(_ webView: WKWebView, readerMode: Bool,
                                   isActive: @escaping () -> Bool = { true }) async -> Extraction? {
        let started = Date()
        var lastChars = -1
        var agreeing = 0
        while true {
            guard isActive() else { return nil }
            let ex = await extract(webView, readerMode: readerMode) ?? Extraction()
            let age = (await evaluate(webView, "performance.now()") as? Double) ?? .greatestFiniteMagnitude
            guard isActive() else { return nil }
            let arranging = (await evaluate(webView, stillArrangingScript) as? Bool) ?? false
            guard isActive() else { return nil }
            let chars = ex.chars
            agreeing = chars > 0 && chars == lastChars && !arranging ? agreeing + 1 : 0
            lastChars = chars
            let elapsed = Date().timeIntervalSince(started) * 1000
            let mature = age >= 1500
            let settled: Bool
            if elapsed >= 10_000 {
                settled = true
            } else if arranging {
                settled = false
            } else if !webView.isLoading && webView.estimatedProgress >= 1 {
                settled = (agreeing >= 1 && mature) || (chars == 0 && elapsed >= 3000)
            } else {
                // Still loading (often only ads and trackers): five readings in a
                // row agree and there's real text.
                settled = agreeing >= 4 && chars >= 500
            }
            if settled { return ex }
            try? await Task.sleep(nanoseconds: 350_000_000)
        }
    }

    /// True while a page is known to be still putting its text in place, however
    /// loaded and unchanging it looks. Mobile Wikipedia (any MediaWiki site in its
    /// phone skin) hides every section with a style rule until its own script has
    /// run, and only then folds them in the way the page script can open. Read in
    /// between, such a page is its introduction and a row of headings: two readings
    /// agree on that, and the settling rule above is satisfied. On a slow start that
    /// is what was read: 31 sentences of an article of several hundred.
    private static let stillArrangingScript = """
    (function() {
        try {
            if (window.mw && mw.loader && mw.loader.getState && mw.config && mw.config.get('skin') === 'minerva') {
                var s = mw.loader.getState('mobile.init');
                return s === 'loading' || s === 'loaded' || s === 'executing' ||
                    (s === 'registered' && performance.now() < 4000);
            }
        } catch (e) {}
        return false;
    })()
    """

    /// [sentence] as a JSON string literal, for highlightScript.
    static func jsonLiteral(_ s: String) -> String {
        guard let data = try? JSONEncoder().encode(s), let text = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return text
    }
}

/// Loads the next chapter of a web page in a hidden web view and reads its text,
/// so reading carries on with the screen off: the Android service's
/// extractInBackground. It shares the visible view's cookies, so a chapter behind
/// a login works too.
@MainActor
final class ChapterLoader: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var waiting: CheckedContinuation<Bool, Never>?

    struct Chapter {
        let url: String
        let title: String
        let extraction: Extraction
    }

    func load(_ url: String, readerMode: Bool) async -> Chapter? {
        guard let target = URL(string: url) else { return nil }
        for attempt in 1...3 {
            // A real viewport, so the page lays out as on screen and the script
            // skips and numbers the same blocks.
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
            view.navigationDelegate = self
            webView = view
            let loaded = await navigate(view, to: target)
            if loaded, let ex = await PageScripting.extractWhenSettled(view, readerMode: readerMode,
                                                                      isActive: { [weak self] in self?.webView === view }),
               !ex.texts.isEmpty {
                let chapter = Chapter(url: view.url?.absoluteString ?? url, title: view.title ?? "", extraction: ex)
                discard(view)
                return chapter
            }
            discard(view)
            if attempt < 3 { try? await Task.sleep(nanoseconds: 2_000_000_000) }
        }
        return nil
    }

    private func discard(_ view: WKWebView) {
        view.stopLoading()
        view.navigationDelegate = nil
        if webView === view { webView = nil }
    }

    private func navigate(_ view: WKWebView, to url: URL) async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            waiting = cont
            view.load(URLRequest(url: url))
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                self?.finish(false)
            }
        }
    }

    private func finish(_ ok: Bool) {
        waiting?.resume(returning: ok)
        waiting = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        finish(false)
    }

    /// An HTTP error is a failure, not a page to read: reading the error page
    /// aloud as the next chapter is what this avoids.
    // The async forms of the delegate methods: their imported signatures can't
    // drift from the SDK's, which would leave a method silently never called.
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if let http = navigationResponse.response as? HTTPURLResponse, http.statusCode >= 400,
           navigationResponse.isForMainFrame {
            finish(false)
            return .cancel
        }
        return .allow
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(false) }
}

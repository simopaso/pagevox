import Combine
import PageVoxCore
import SwiftUI
import UIKit
import WebKit

/// The one visible WKWebView and everything the browser part of the app does
/// with it: the Android app's WebViewContainer.kt.
///
/// The view is created once and owned here, not by SwiftUI, so moving it between
/// the phone layout and the side-rail layout (folding an iPhone Duo) re-parents
/// the same view instead of reloading the page, which would throw away the
/// extracted sentences mid-read.
@MainActor
final class PageController: NSObject, ObservableObject {
    let webView: WKWebView
    @Published private(set) var url = ""
    @Published private(set) var title = ""
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var isLoading = false
    @Published private(set) var progress = 0.0
    /// A navigation has started but the new document hasn't been committed: the
    /// old page is still the one on screen, and its text must not be read as the
    /// new one's (the Android app's navigationPending).
    @Published private(set) var navigationPending = false

    /// The page under the finger, from the tapped character on.
    var onTapText: ((String) -> Void)?
    /// A new document has replaced the old one (Android's onPageStarted).
    var onCommit: ((String) -> Void)?
    var onFinish: ((String) -> Void)?
    var onTitle: ((String, String) -> Void)?
    var onLog: ((String) -> Void)?

    private var bag = Set<AnyCancellable>()
    private var readerMode = false
    private var forceDark = false
    private var crashes: [Date] = []

    override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        // Sites check for a Safari user agent and give a lesser page to anything
        // else; WKWebView's own has no Safari token.
        config.applicationNameForUserAgent = "Version/26.0 Mobile/15E148 Safari/604.1"
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.allowsBackForwardNavigationGestures = true
        webView.isFindInteractionEnabled = true
        // The page's viewport starts at the view's top edge, which is what the tap
        // script's coordinates assume; SwiftUI keeps the view out of the bars.
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.navigationDelegate = self
        webView.uiDelegate = self

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        webView.addGestureRecognizer(tap)

        webView.publisher(for: \.url).receive(on: DispatchQueue.main)
            .sink { [weak self] u in MainActor.assumeIsolated { self?.url = u?.absoluteString ?? "" } }
            .store(in: &bag)
        webView.publisher(for: \.title).receive(on: DispatchQueue.main)
            .sink { [weak self] t in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.title = t ?? ""
                    if let t, !t.isEmpty { self.onTitle?(self.url, t) }
                }
            }
            .store(in: &bag)
        webView.publisher(for: \.canGoBack).receive(on: DispatchQueue.main)
            .sink { [weak self] v in MainActor.assumeIsolated { self?.canGoBack = v } }
            .store(in: &bag)
        webView.publisher(for: \.canGoForward).receive(on: DispatchQueue.main)
            .sink { [weak self] v in MainActor.assumeIsolated { self?.canGoForward = v } }
            .store(in: &bag)
        webView.publisher(for: \.isLoading).receive(on: DispatchQueue.main)
            .sink { [weak self] v in MainActor.assumeIsolated { self?.isLoading = v } }
            .store(in: &bag)
        webView.publisher(for: \.estimatedProgress).receive(on: DispatchQueue.main)
            .sink { [weak self] v in MainActor.assumeIsolated { self?.progress = v } }
            .store(in: &bag)
    }

    // MARK: - Navigation

    func load(_ address: String) {
        // The manual's address includes the app's install path, which changes on
        // every install: a stored one is resolved again by name.
        let s = isManualUrl(address) ? manualUrl() : address
        guard let u = URL(string: s) else { return }
        if u.isFileURL {
            webView.loadFileURL(u, allowingReadAccessTo: u.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: u))
        }
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reload() { webView.reload() }
    func stopLoading() { webView.stopLoading() }

    func findInPage() {
        webView.findInteraction?.presentFindNavigator(showingReplace: false)
    }

    // MARK: - Page appearance

    func apply(readerMode: Bool, forceDark: Bool, zoom: Int) {
        let changed = readerMode != self.readerMode || forceDark != self.forceDark
        self.readerMode = readerMode
        self.forceDark = forceDark
        webView.pageZoom = CGFloat(zoom) / 100
        if changed { applyStyles() }
    }

    private func applyStyles() {
        let core = TextCore.shared
        run(readerMode ? core.applyReaderScript : core.removeReaderScript)
        run(forceDark ? PageController.darkOn : PageController.darkOff)
    }

    // "Dark mode for web pages": WebKit has no forced dark rendering like
    // Chromium's, so the page is inverted, and pictures inverted back.
    private static let darkOn = """
    (function() {
        if (document.getElementById('__pagevox_dark__')) return;
        var s = document.createElement('style');
        s.id = '__pagevox_dark__';
        s.textContent = 'html { filter: invert(1) hue-rotate(180deg); background: #fff; }' +
            'img, video, picture, canvas, iframe, svg image, [style*="background-image"] {' +
            ' filter: invert(1) hue-rotate(180deg); }';
        (document.head || document.documentElement).appendChild(s);
    })();
    """
    private static let darkOff = """
    (function() { var e = document.getElementById('__pagevox_dark__'); if (e) e.remove(); })();
    """

    // MARK: - Reading

    func highlight(_ sentence: String) {
        run(TextCore.shared.highlightScript(sentenceJson: PageScripting.jsonLiteral(sentence)))
    }

    func clearHighlight() { run(TextCore.shared.clearHighlightScript) }

    func extractWhenSettled() async -> Extraction? {
        let view = webView
        let shown = url
        return await PageScripting.extractWhenSettled(webView, readerMode: readerMode) { [weak self] in
            self?.webView === view && self?.url == shown
        }
    }

    private func run(_ script: String) {
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard g.state == .ended, !navigationPending else { return }
        let p = g.location(in: webView)
        // Device pixels: the script divides by devicePixelRatio, which in WebKit
        // includes the page zoom, so this lands on the right CSS pixel at any
        // text size.
        let scale = webView.window?.screen.scale ?? 3
        let script = TextCore.shared.tapScript(pxX: Float(p.x * scale), pxY: Float(p.y * scale))
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            guard let text = result as? String, !text.isEmpty else { return }
            self?.onTapText?(text)
        }
    }

    // MARK: - Dialogs

    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var vc = scene?.keyWindow?.rootViewController
        while let presented = vc?.presentedViewController { vc = presented }
        return vc
    }

    private func present(_ alert: UIAlertController) -> Bool {
        guard let vc = PageController.topViewController() else { return false }
        vc.present(alert, animated: true)
        return true
    }
}

extension PageController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

// The async forms of the delegate methods throughout: their imported signatures
// can't drift from the SDK's, which would leave a method silently never called.
extension PageController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let u = action.request.url, let scheme = u.scheme?.lowercased() else { return .allow }
        // javascript: and blob: must stay here: a javascript:void(0) link is most
        // of the web's buttons.
        if ["http", "https", "about", "data", "blob", "javascript", "file"].contains(scheme) {
            if action.targetFrame == nil {
                // target=_blank: this browser has one window.
                webView.load(action.request)
                return .cancel
            }
            return .allow
        }
        // Mail, phone, maps, another app's link: the system's.
        _ = await UIApplication.shared.open(u)
        return .cancel
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame, !response.canShowMIMEType, let u = response.response.url else {
            return .allow
        }
        // A file to download. Downloads go to Safari, which saves to Files: a
        // link that never commits must also end the pending navigation.
        navigationPending = false
        let name = response.response.suggestedFilename ?? u.lastPathComponent
        if await confirm(L("download_confirm", name), action: L("download_action")) {
            _ = await UIApplication.shared.open(u)
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        navigationPending = true
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        navigationPending = false
        onCommit?(webView.url?.absoluteString ?? "")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        navigationPending = false
        applyStyles()
        onFinish?(webView.url?.absoluteString ?? "")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationPending = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        navigationPending = false
        let e = error as NSError
        if e.code != NSURLErrorCancelled { onLog?("Load failed: \(e.localizedDescription)") }
    }

    /// The page's renderer died (memory, a crash). It must not take the app and
    /// the voice with it: reload, but a second death within 30 s shows an empty
    /// page instead, to stop a reload loop.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let now = Date()
        crashes = crashes.filter { now.timeIntervalSince($0) < 30 } + [now]
        onLog?("Page renderer ended")
        if crashes.count >= 2 {
            webView.loadHTMLString("<html><body><p>\(L("page_keeps_crashing"))</p></body></html>", baseURL: nil)
        } else {
            webView.reload()
        }
    }

    /// HTTP Basic and Digest sign-in.
    func webView(_ webView: WKWebView,
                 respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let method = challenge.protectionSpace.authenticationMethod
        guard method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest else {
            return (.performDefaultHandling, nil)
        }
        guard challenge.previousFailureCount < 3,
              let (user, password) = await askCredentials(host: challenge.protectionSpace.host) else {
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, URLCredential(user: user, password: password, persistence: .forSession))
    }

    private func askCredentials(host: String) async -> (String, String)? {
        await withCheckedContinuation { (cont: CheckedContinuation<(String, String)?, Never>) in
            let alert = UIAlertController(title: L("http_auth_title"), message: host, preferredStyle: .alert)
            alert.addTextField {
                $0.placeholder = L("http_auth_username")
                $0.textContentType = .username
                $0.autocapitalizationType = .none
            }
            alert.addTextField {
                $0.placeholder = L("http_auth_password")
                $0.textContentType = .password
                $0.isSecureTextEntry = true
            }
            alert.addAction(UIAlertAction(title: L("cancel"), style: .cancel) { _ in cont.resume(returning: nil) })
            alert.addAction(UIAlertAction(title: L("http_auth_sign_in"), style: .default) { [weak alert] _ in
                let user = alert?.textFields?[0].text ?? ""
                let password = alert?.textFields?[1].text ?? ""
                cont.resume(returning: (user, password))
            })
            if !present(alert) { cont.resume(returning: nil) }
        }
    }

    private func confirm(_ message: String, action: String) async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: L("cancel"), style: .cancel) { _ in cont.resume(returning: false) })
            alert.addAction(UIAlertAction(title: action, style: .default) { _ in cont.resume(returning: true) })
            if !present(alert) { cont.resume(returning: false) }
        }
    }
}

extension PageController: WKUIDelegate {
    /// A sign-in button that opens a popup: it opens here instead, as on Android.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.request.url != nil { webView.load(action.request) }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let alert = UIAlertController(title: frame.request.url?.host, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in cont.resume() })
            if !present(alert) { cont.resume() }
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await confirm(message, action: "OK")
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
            alert.addTextField { $0.text = defaultText }
            alert.addAction(UIAlertAction(title: L("cancel"), style: .cancel) { _ in cont.resume(returning: nil) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in
                cont.resume(returning: alert?.textFields?.first?.text)
            })
            if !present(alert) { cont.resume(returning: nil) }
        }
    }
}

/// The page view in SwiftUI. It hands over the controller's view, never a new one.
struct PageView: UIViewRepresentable {
    let controller: PageController
    func makeUIView(context: Context) -> WKWebView { controller.webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

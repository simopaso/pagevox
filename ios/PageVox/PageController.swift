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
    /// The page's background, continued to the edges of the screen.
    @Published private(set) var pageColor = Color(uiColor: .systemBackground)
    /// Light or dark for what lies on [pageColor]; nil until a page is showing.
    @Published private(set) var chromeScheme: ColorScheme?
    /// The phone's own setting, for the sheets and for the page itself.
    @Published private(set) var systemScheme: ColorScheme?
    /// Why the page that was asked for didn't open, until another one is asked
    /// for. WebKit shows nothing by itself for a page that fails before it
    /// starts (no network, no such site): the old page just stays, or a blank one.
    @Published private(set) var loadError: String?
    private var failedUrl: String?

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
    /// The dark style is on and has inverted this page.
    private var inverted = false
    private var crashes: [Date] = []

    override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        // Sites check for a Safari user agent and give a lesser page to anything
        // else; WKWebView's own has no Safari token.
        config.applicationNameForUserAgent = "Version/26.0 Mobile/15E148 Safari/604.1"
        // A phone-sized frame until it is on screen: a Shortcut can start reading in
        // an app that has no window yet, and a page laid out at zero width has
        // nothing the text script counts as shown.
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        super.init()
        webView.allowsBackForwardNavigationGestures = true
        webView.isFindInteractionEnabled = true
        // The page's viewport starts at the view's top edge, which is what the tap
        // script's coordinates assume; SwiftUI keeps the view out of the bars.
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.navigationDelegate = self
        webView.uiDelegate = self
        // Pull down to reload, as in every iPhone browser.
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(pulled(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refresh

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
        webView.publisher(for: \.underPageBackgroundColor).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.updateColors() } }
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

    /// Asks again for the page that didn't open.
    func retry() {
        if let failedUrl { load(failedUrl) } else { webView.reload() }
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }

    /// Asks for the page again, whether or not it has arrived yet. One that is
    /// still on its way is asked for again when it arrives: there is nothing to
    /// reload before that, and loading its address anew would put it in the
    /// Back list twice.
    func loadAgain() {
        guard webView.url != nil else { return }
        if navigationPending || (webView.isLoading && !hasPage) {
            reloadOwed = true
        } else {
            webView.reload()
        }
    }
    private var hasPage = false
    private var reloadOwed = false

    // MARK: - Back and Forward over the app's restarts

    /// Where Back and Forward lead is the web view's to know, and it went with
    /// the app whenever iOS ended it: after any longer break Back was dead on the
    /// page the app came back to (1.8). So WebKit's own record of it, the list of
    /// pages with how far each was scrolled, is written to a file when the app
    /// leaves the screen and put back at launch. The page it ends on is kept
    /// beside it: the record itself can't be read without being put to use, and
    /// it is only wanted when the app is about to open that same page.
    private struct SavedHistory: Codable {
        var url: String
        var state: Data
    }

    /// Nothing is written before the file has been read: a save from the empty
    /// web view of a launch would be the end of it.
    private var historyRead = false
    /// "Clear history" was used: this run's pages are not kept either.
    private var historyForgotten = false

    private static var historyFile: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return folder.appendingPathComponent("page-history.plist")
    }

    func saveHistory() {
        guard historyRead, !historyForgotten, let url = webView.url?.absoluteString, isWebUrl(url),
              let state = webView.interactionState as? Data else { return }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(SavedHistory(url: url, state: state)) else { return }
        var file = Self.historyFile
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        guard (try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil
        else { return }
        // Where the user has been doesn't belong in a backup of the phone.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }

    /// Puts the saved list back when it ends on [first], the page the app is
    /// about to open, which opens that page too. False when there is nothing to
    /// put back: the caller then opens the page itself.
    func restoreHistory(endingOn first: String) -> Bool {
        historyRead = true
        guard isWebUrl(first), let data = try? Data(contentsOf: Self.historyFile),
              let saved = try? PropertyListDecoder().decode(SavedHistory.self, from: data),
              normalizeForCompare(saved.url) == normalizeForCompare(first) else { return false }
        webView.interactionState = saved.state
        // A record written by another version of iOS may be refused: then there
        // is no page in the list, and nothing on its way.
        let list = webView.backForwardList
        guard list.currentItem != nil else { return false }
        // Counts only: the log is something the user copies out of the app.
        onLog?("History: \(list.backList.count) back, \(list.forwardList.count) forward")
        return true
    }

    /// A page has been opened some other way before the list could be put back
    /// (a Shortcut): from here on it is this run's list that is kept.
    func keepHistoryFromNow() { historyRead = true }

    /// With "Clear history": the file goes, and nothing more is written in this
    /// run, or the next launch would bring back the pages that were just cleared.
    func forgetHistory() {
        historyForgotten = true
        try? FileManager.default.removeItem(at: Self.historyFile)
    }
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
        webView.evaluateJavaScript(forceDark ? PageController.darkOn : PageController.darkOff) { [weak self] result, _ in
            self?.inverted = result as? Bool ?? false
            self?.updateColors()
        }
    }

    /// Takes the page's background for the rest of the screen, and light or dark
    /// for the clock and buttons on it from how bright it is.
    ///
    /// That overrides the window's appearance, which a page would see as the
    /// phone's setting (prefers-color-scheme): a white page would turn the window
    /// light, and a page that adapts would then never be dark again. So the web view
    /// is pinned to the phone's real setting, read from the screen: the scene
    /// already has the window's override in it.
    func updateColors() {
        guard let scene = webView.window?.windowScene else { return }
        let style = scene.screen.traitCollection.userInterfaceStyle
        guard style != .unspecified else { return }
        if webView.overrideUserInterfaceStyle != style { webView.overrideUserInterfaceStyle = style }
        let system: ColorScheme = style == .dark ? .dark : .light
        if systemScheme != system { systemScheme = system }
        guard webView.url != nil else { return }
        let base = (webView.underPageBackgroundColor ?? .systemBackground)
            .resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (1, 1, 1, 1)
        base.getRed(&r, green: &g, blue: &b, alpha: &a)
        if inverted { (r, g, b) = (1 - r, 1 - g, 1 - b) }
        let color = Color(red: r, green: g, blue: b)
        if pageColor != color { pageColor = color }
        let scheme: ColorScheme = 0.299 * r + 0.587 * g + 0.114 * b < 0.5 ? .dark : .light
        #if DEBUG
        DebugLog.write("colors phone=\(style.rawValue) scene=\(scene.traitCollection.userInterfaceStyle.rawValue) "
                       + "page=\(r),\(g),\(b) inverted=\(inverted)")
        #endif
        if chromeScheme != scheme { chromeScheme = scheme }
    }

    // "Dark mode for web pages": WebKit has no forced dark rendering like
    // Chromium's, so the page is inverted, and pictures inverted back. A page that
    // is dark already is left alone, or it would turn white. True if inverted.
    private static let darkOn = """
    (function() {
        if (document.getElementById('__pagevox_dark__')) return true;
        var els = [document.body, document.documentElement];
        for (var i = 0; i < els.length; i++) {
            var c = els[i] && getComputedStyle(els[i]).backgroundColor.match(/[\\d.]+/g);
            if (!c || c.length < 3 || (c.length > 3 && Number(c[3]) === 0)) continue;
            if (0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2] < 128) return false;
            break;
        }
        var s = document.createElement('style');
        s.id = '__pagevox_dark__';
        s.textContent = 'html { filter: invert(1) hue-rotate(180deg); background: #fff; }' +
            'img, video, picture, canvas, iframe, svg image, [style*="background-image"] {' +
            ' filter: invert(1) hue-rotate(180deg); }';
        (document.head || document.documentElement).appendChild(s);
        return true;
    })();
    """
    private static let darkOff = """
    (function() { var e = document.getElementById('__pagevox_dark__'); if (e) e.remove(); return false; })();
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

    /// The page's text as it is this moment, without waiting for it to settle.
    func extractNow() async -> Extraction? {
        await PageScripting.extract(webView, readerMode: readerMode)
    }

    private func run(_ script: String) {
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    @objc private func pulled(_ control: UIRefreshControl) {
        webView.reload()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { control.endRefreshing() }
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
        if loadError != nil { loadError = nil }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        navigationPending = false
        if loadError != nil { loadError = nil }
        inverted = false
        updateColors()
        onCommit?(webView.url?.absoluteString ?? "")
        hasPage = true
        if reloadOwed {
            reloadOwed = false
            webView.reload()
        }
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
        reloadOwed = false
        let e = error as NSError
        // Not a page we stopped ourselves, nor a link handed on as a download
        // (WebKit's own error 102, "frame load interrupted"), nor a sound or
        // video file that WebKit goes on to play itself (204).
        guard e.code != NSURLErrorCancelled,
              !(e.domain == "WebKitErrorDomain" && (e.code == 102 || e.code == 204)) else { return }
        onLog?("Load failed: \(e.localizedDescription)")
        failedUrl = (e.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap { isWebUrl($0) ? $0 : nil }
        loadError = e.localizedDescription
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
            // iOS ends the renderer of an app that has been away for a while, and
            // often WebKit's network process with it, which is where the cookies
            // with no date are held. They go back first, or the page that loads
            // here is the site's age check or sign-in (SessionCookies.swift).
            SessionCookies.shared.heal(atMost: 2) { [weak self] in _ = self?.webView.reload() }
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
/// The one web view, in whichever layout is on screen.
///
/// It is not handed to SwiftUI itself. Opening or closing the phone, or hiding the
/// second side, swaps one layout for another, and SwiftUI builds the new one's
/// views before it takes the old one's down: given the web view directly, the old
/// layout would take it off the screen again on its way out, and the page would be
/// blank until the app was restarted. Each layout gets a holder of its own, the
/// newest holder takes the web view, and an old holder that goes takes nothing
/// with it. The Android app's movableContentOf, for the same reason: the page must
/// not be loaded again, or the sentences being read are gone.
struct PageView: UIViewRepresentable {
    let controller: PageController
    func makeUIView(context: Context) -> PageHolder { PageHolder(controller.webView) }
    func updateUIView(_ view: PageHolder, context: Context) {}
}

final class PageHolder: UIView {
    private let page: WKWebView

    init(_ page: WKWebView) {
        self.page = page
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    /// Only on coming onto the screen: a holder on its way out never takes the
    /// web view back from the one that replaced it.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, page.superview !== self else { return }
        page.removeFromSuperview()
        page.translatesAutoresizingMaskIntoConstraints = true
        page.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        page.frame = bounds
        addSubview(page)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if page.superview === self { page.frame = bounds }
    }
}

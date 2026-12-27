import Combine
import SwiftUI
import WebKit

/// Owns the one WKWebView, and publishes its address and title for the UI.
@MainActor
final class WebStore: ObservableObject {
    let webView: WKWebView
    @Published private(set) var url = ""
    @Published private(set) var title = ""
    private var bag = Set<AnyCancellable>()

    init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        // KVO rather than a navigation delegate: the address and title are all the
        // trial needs, and receive(on: main) keeps the updates on the main actor.
        webView.publisher(for: \.url)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] u in
                MainActor.assumeIsolated { self?.url = u?.absoluteString ?? "" }
            }
            .store(in: &bag)
        webView.publisher(for: \.title)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] t in
                MainActor.assumeIsolated { self?.title = t ?? "" }
            }
            .store(in: &bag)
    }

    func open(_ typed: String) {
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        if !s.contains("://") {
            if s.contains(".") && !s.contains(" ") {
                s = "https://" + s
            } else {
                let q = s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s
                s = "https://duckduckgo.com/?q=" + q
            }
        }
        guard let u = URL(string: s), u.scheme == "https" || u.scheme == "http" else { return }
        webView.load(URLRequest(url: u))
    }

    func extract() async -> Extraction? {
        await withCheckedContinuation { (cont: CheckedContinuation<Extraction?, Never>) in
            webView.evaluateJavaScript(PageText.extractScript) { result, _ in
                guard let json = result as? String, let data = json.data(using: .utf8),
                      let ex = try? JSONDecoder().decode(Extraction.self, from: data) else {
                    cont.resume(returning: nil)
                    return
                }
                cont.resume(returning: ex)
            }
        }
    }
}

struct WebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

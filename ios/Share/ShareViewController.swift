import UIKit
import UniformTypeIdentifiers

/// "PageVox" in the share sheet: sends the shared page or link to the app and
/// opens it there. The iPhone's answer to Android's "open with": an app can't
/// take over links here without Apple's entitlement.
///
/// A share extension has no approved way to open its own app. This one walks up
/// the responder chain to the UIApplication it is hosted in and asks that to open
/// pagevox://open?url=…, which is what browsers' "Open in …" extensions do. Should
/// iOS stop allowing it, the sheet says so instead of closing as if it had worked.
final class ShareViewController: UIViewController {
    private var started = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        Task { @MainActor in
            guard let link = await sharedLink(), let target = appLink(for: link) else {
                return fail()
            }
            openInApp(target)
        }
    }

    /// The first web address among what was shared: a link itself, or one in text.
    private func sharedLink() async -> URL? {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let url = try? await p.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL, isWeb(url) {
                return url
            }
        }
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            guard let text = try? await p.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String,
                  let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            if let url = detector.matches(in: text, range: range).compactMap(\.url).first(where: isWeb) { return url }
        }
        return nil
    }

    private func isWeb(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http"
    }

    private func appLink(for url: URL) -> URL? {
        var c = URLComponents()
        c.scheme = "pagevox"
        c.host = "open"
        c.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        return c.url
    }

    private func openInApp(_ link: URL) {
        // UIApplication's open(_:options:completionHandler:) is marked unavailable
        // to extensions, and Xcode refuses to build an extension without that
        // marking in force, so the method is called by its Objective-C name.
        typealias Completion = @convention(block) (Bool) -> Void
        typealias Open = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, Completion?) -> Void
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var app: NSObject?
        var responder: UIResponder? = self
        while let r = responder, app == nil {
            if r is UIApplication { app = r }
            responder = r.next
        }
        // Not in the chain (the sheet is hosted by another process on some
        // versions): the extension's own application object, also by name.
        if app == nil {
            let shared = NSSelectorFromString("sharedApplication")
            let type = UIApplication.self as AnyObject
            if type.responds(to: shared), let found = type.perform(shared)?.takeUnretainedValue() {
                app = found as? NSObject
            }
        }
        guard let app, app.responds(to: selector), let imp = app.method(for: selector) else { return fail() }
        let open = unsafeBitCast(imp, to: Open.self)
        let completion: Completion = { [weak self] ok in
            DispatchQueue.main.async {
                if ok { self?.done() } else { self?.fail() }
            }
        }
        open(app, selector, link as NSURL, NSDictionary(), completion)
    }

    private func done() {
        extensionContext?.completeRequest(returningItems: nil)
    }

    private func fail() {
        let alert = UIAlertController(title: "PageVox",
                                      message: NSLocalizedString("share_failed", comment: ""),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in self?.done() })
        present(alert, animated: true)
    }
}

import SwiftUI
import WebKit
import WireKit

/// A watch app's own settings page (docs/apps.md, "Settings pages").
struct SettingsPage: UIViewRepresentable {
    let package: String, html: String

    var local = false, preview = false

    func makeCoordinator() -> SettingsBridge { SettingsBridge(package: package, local: local, preview: preview) }

    func makeUIView(context: Context) -> WKWebView { context.coordinator.webView(html) }

    func updateUIView(_ view: WKWebView, context: Context) {}
}

/// What the page can do: read and write its own app's settings, set (never read) that app's headers and sign-ins, and
/// send requests with them to hosts the user allows, and make the phone tick. Refusals reach the page as an Error whose message is `invalid`,
/// `token`, `full`, `denied` or `failed`.
@MainActor final class SettingsBridge: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    let package: String
    let local: Bool, preview: Bool
    private var values: [String: String] = [:]

    init(package: String, local: Bool = false, preview: Bool = false) {
        self.package = package
        self.local = local || preview
        self.preview = preview
    }
    private weak var view: WKWebView?
    /// The last question to the user: the next waits for it.
    private var asking: Task<Bool, Never>?
    // kept: a new one wakes the Taptic Engine first, too late for a finger that is moving
    private let impact = UIImpactFeedbackGenerator(style: .medium), selection = UISelectionFeedbackGenerator()

    func webView(_ html: String) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "fmc")
        let v = WKWebView(frame: .zero, configuration: c)
        view = v
        v.navigationDelegate = self
        v.isOpaque = false
        v.backgroundColor = .systemGroupedBackground
        #if DEBUG
        v.isInspectable = true
        #endif
        v.loadHTMLString(settingsDocument(html), baseURL: nil)
        return v
    }

    /// Only the document itself: a link or `location = …` could carry the settings out.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard message.frameInfo.isMainFrame, let a = message.body as? [String] else { return (nil, "invalid") }
        let r = await call(a)
        if !preview, r.1 == nil, ["set", "setHeader", "setSecret", "login", "logout"].contains(a.first) { RPCListener.shared.changed(package) }
        return r
    }

    /// The user's answer for `host`, asked here when there is none; Don't Allow only says no to this once.
    private func allowed(_ host: String) async -> Bool {
        let before = asking
        let t = Task {
            _ = await before?.value
            if let answer = Permissions.shared.grants(package)["http:\(host)"] { return answer }
            guard var top = view?.window?.rootViewController else { return false }
            while let next = top.presentedViewController { top = next }
            let yes = await withCheckedContinuation { c in
                let a = UIAlertController(title: String(localized: "\(package) wants to read and change data on \(host)"),
                                          message: nil, preferredStyle: .alert)
                a.addAction(UIAlertAction(title: String(localized: "Don't Allow"), style: .cancel) { _ in c.resume(returning: false) })
                a.addAction(UIAlertAction(title: String(localized: "Allow"), style: .default) { _ in c.resume(returning: true) })
                top.present(a, animated: true)
            }
            if yes { Permissions.shared.set(package, "http:\(host)", true) }
            return yes
        }
        asking = t
        return await t.value
    }

    private func call(_ a: [String]) async -> (Any?, String?) {
        // A file can claim a store app's name. Never give it the app's signed-in requests.
        if local, !["get", "set", "haptic"].contains(a.first) { return (nil, "denied") }
        let store = PhoneServices.storage
        switch (a.first, a.count) {
        case ("get", 2):
            guard let key = try? storageKey(Data(a[1].utf8)) else { return (nil, "invalid") }
            if preview { return (values[key] ?? NSNull(), nil) }
            let text = store.get(package, key).flatMap { String(data: $0, encoding: .utf8) }
            if local, let text, settingValue(text, lines: true) == nil { return (NSNull(), nil) }
            return (text ?? NSNull(), nil)
        case ("set", 3):
            guard let key = try? storageKey(Data(a[1].utf8)) else { return (nil, "invalid") }
            if preview, a[2].isEmpty { values[key] = nil; return (NSNull(), nil) }
            if a[2].isEmpty { store.delete(package, key); return (NSNull(), nil) }
            if looksSecret(a[2]) { return (nil, "token") }
            guard let value = settingValue(a[2], lines: true) else { return (nil, "invalid") }
            if preview { values[key] = a[2]; return (NSNull(), nil) }
            do { try store.put(package, key, value) } catch { return (nil, "full") }
            return (NSNull(), nil)
        case ("headers", 2):
            guard let host = headerHost(a[1]) else { return (nil, "invalid") }
            return (Permissions.shared.headers(package, host).map(\.name).filter { !$0.hasPrefix("$") }
                + (Logins.shared.get(package, host) == nil ? [] : ["Authorization"]), nil)
        case ("secrets", 2):
            guard let host = headerHost(a[1]) else { return (nil, "invalid") }
            return (Permissions.shared.headers(package, host).map(\.name).filter { $0.hasPrefix("$") }.map { String($0.dropFirst()) }, nil)
        case ("setSecret", 4):
            guard let host = headerHost(a[1]), let h = settingsSecret(a[2], a[3]) else { return (nil, "invalid") }
            Permissions.shared.setHeader(package, host, h)
            return (NSNull(), nil)
        case ("setHeader", 4):
            guard let host = headerHost(a[1]), let h = settingsHeader(a[2], a[3]) else { return (nil, "invalid") }
            Permissions.shared.setHeader(package, host, h)
            return (NSNull(), nil)
        case ("request", 4):
            guard let (c, keep) = settingsCall(a[1], a[2], a[3]), headerHost(c.host) != nil else { return (nil, "invalid") }
            guard await allowed(c.host) else { return (nil, "denied") }
            guard let r = try? await PhoneServices.shared.http(c, package: package, limit: keep == nil ? settingsReplyMax : keepPageDownloadMax)
            else { return (nil, "failed") }
            let body = keep.map { keepFields(r.body, $0) } ?? r.body
            guard body.count <= settingsReplyMax else { return (nil, "failed") }
            return (["status": r.code, "body": String(decoding: body, as: UTF8.self)] as [String: Any], nil)
        case ("login", 6):
            guard let host = headerHost(a[1]), let r = OAuthRequest(authorize: a[2], token: a[3], client: a[4], scope: a[5])
            else { return (nil, "invalid") }
            guard await allowed(host), let window = view?.window else { return (nil, "denied") }
            do { try await Logins.shared.signIn(package, host, r, over: window) } catch {
                return (nil, error as? Logins.Failure == .denied ? "denied" : "failed")
            }
            return (NSNull(), nil)
        case ("logout", 2):
            guard let host = headerHost(a[1]) else { return (nil, "invalid") }
            Logins.shared.set(package, host, nil)
            return (NSNull(), nil)
        case ("haptic", 2):
            switch a[1] {
            case "tap": impact.impactOccurred(); selection.prepare()
            case "tick": selection.selectionChanged(); selection.prepare()
            case "error": UINotificationFeedbackGenerator().notificationOccurred(.error)
            default: return (nil, "invalid")
            }
            return (NSNull(), nil)
        default: return (nil, "invalid")
        }
    }
}

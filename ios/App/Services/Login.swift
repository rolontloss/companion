import AuthenticationServices
import WireKit

/// The sign-ins of watch apps (`fmc.login`), one per (package, host), in the Keychain next to the headers. The access
/// token goes on that app's requests to the host and nowhere else: not to the page, the watch or the log.
@MainActor final class Logins: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = Logins()
    enum Failure: Error { case denied, failed }

    private var window: ASWebAuthenticationSession?
    private var anchor = ASPresentationAnchor()
    /// Refreshes under way: a service that rotates refresh tokens ends the sign-in when one is used twice.
    private var renewing: [String: Task<String?, Error>] = [:]

    private func key(_ package: String, _ host: String) -> String { "o|\(package)|\(host)" }

    func get(_ package: String, _ host: String) -> OAuthLogin? {
        Keychain.get(key(package, host)).flatMap { try? JSONDecoder().decode(OAuthLogin.self, from: Data($0.utf8)) }
    }

    func set(_ package: String, _ host: String, _ login: OAuthLogin?) {
        Keychain.set(key(package, host), login.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) })
    }

    /// The system's sign-in window, then the tokens. It replaces an Authorization header set by hand.
    func signIn(_ package: String, _ host: String, _ r: OAuthRequest, over anchor: ASPresentationAnchor) async throws {
        let verifier = oauthRandom(), state = oauthRandom()
        guard window == nil, let page = r.page(verifier: verifier, state: state) else { throw Failure.failed }
        self.anchor = anchor
        defer { window = nil }
        let back: URL = try await withCheckedThrowingContinuation { c in
            let w = ASWebAuthenticationSession(url: page, callbackURLScheme: "fmc") { url, _ in
                if let url { c.resume(returning: url) } else { c.resume(throwing: Failure.denied) }
            }
            w.presentationContextProvider = self
            window = w
            w.start() // when it can't, the handler gets the error
        }
        guard let code = oauthCode(back, state: state),
              let (status, reply) = try? await Self.post(r.token, r.exchange(code: code, verifier: verifier)), status == 200,
              let login = OAuthLogin(reply: reply, token: r.token, client: r.client, now: .now) else { throw Failure.failed }
        Permissions.shared.setHeader(package, host, HTTPHeader(name: "Authorization", value: ""))
        set(package, host, login)
    }

    /// The access token for a request to `host`, a new one when the old is about to end; nil: not signed in (any more).
    func bearer(_ package: String, _ host: String) async throws -> String? {
        guard let old = get(package, host) else { return nil }
        guard old.due(.now) else { return old.access }
        let k = key(package, host)
        // its own task: a caller's deadline must not lose a rotated refresh token
        let t = renewing[k] ?? Task {
            defer { renewing[k] = nil }
            let (status, reply) = try await Self.post(old.token, old.renewal)
            let new = status == 200 ? old.renewed(reply, now: .now) : nil
            guard new != nil || oauthEnded(code: status, reply: reply) else { throw RPCStatus.unavailable }
            // signed out or in again meanwhile: that answer stands
            if get(package, host) == old { set(package, host, new) }
            return new?.access
        }
        renewing[k] = t
        return try await t.value
    }

    /// The host refused this token (401): the next request gets a new one first.
    func refused(_ package: String, _ host: String, _ access: String) {
        guard var l = get(package, host), l.access == access, l.refresh != nil else { return }
        l.expires = .distantPast
        set(package, host, l)
    }

    private nonisolated static func post(_ url: URL, _ form: Data) async throws -> (Int, Data) {
        var r = URLRequest(url: url, timeoutInterval: 6)
        r.httpMethod = "POST"
        r.httpBody = form
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("FMC-Companion", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: r, delegate: SameHost())
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }
}

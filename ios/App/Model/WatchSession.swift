import Foundation
import WireKit

/// Owns every Bluetooth conversation with the watch, one at a time: a read, an app or firmware install, a change to
/// the faces or pages, a turn of the RPC listener.
///
/// The phone shares the link Nothing X holds, and several K sessions ride it (the RPC listener keeps its own open).
/// Every K host sees every K reply and a reply carries no request id, so each exchange goes through `run`, and no two
/// conversations interleave.
actor WatchSession {
    /// The one session of the app.
    static let shared = WatchSession()

    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private func lock() async {
        if busy { await withCheckedContinuation { waiters.append($0) } } else { busy = true }
    }

    private func unlock() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    /// Runs `body` as the watch's only conversation; the next one waits until it returns or throws.
    func run<T: Sendable>(_ body: @Sendable () async throws -> T) async rethrows -> T {
        await lock()
        defer { unlock() }
        return try await body()
    }

    /// A K session on `link` and the loader it reads: the K kept in the keychain first, read again once when it gets
    /// no answer (K changes with a factory reset). `known`: the app headers the phone kept from its last read of this
    /// watch, so a stub that lists its apps is asked only for those that changed. Call it inside `run`.
    @MainActor static func open(_ link: BLELink, known: [Int: PackageHeader] = [:]) async throws -> (KSession, LoaderState?) {
        let account = "k-\(link.watchID?.uuidString ?? "")"
        let cached = Keychain.get(account)
        let (session, secret) = try await KSession.open(link: link, secretHex: cached, register: false)
        Keychain.set(account, secret)
        if let state = try await readLoader(session, known: known) { return (session, state) }
        guard cached != nil else { return (session, nil) }
        let (fresh, newSecret) = try await KSession.open(link: link, register: false)
        Keychain.set(account, newSecret)
        return (fresh, try await readLoader(fresh, known: known))
    }
}

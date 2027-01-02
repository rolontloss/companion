import Foundation
import Observation
import SwiftUI
import WireKit

/// The watch as the app knows it: the connection, what the watch can do, its apps and faces, and what needs fixing.
///
/// Tabs read it from the environment and call its methods; none of them talks to the watch. Every conversation goes
/// through `WatchSession`, and every read is kept in `WatchCache`, so the lists are on screen at launch before
/// Bluetooth answers and a watch that lists its apps is asked only for the ones that changed.
@MainActor @Observable final class Watch {
    /// One per app: the RPC listener, App Intents and the widgets' snapshot all read this one.
    static let shared = Watch()

    /// Where the connection is.
    enum Phase: Equatable {
        case idle, checking
        /// Connected; nil = stock firmware (or a stub from before 2026-11-13, which has no K).
        case checked(LoaderState?)
        case failed(String)
    }

    var phase = Phase.idle

    /// The watch as this connection read it; nil before a read and on stock firmware.
    var loader: LoaderState? {
        if case .checked(let s) = phase { s } else { nil }
    }

    /// The watch the lists show: the last read while a new one runs, and the one kept from an earlier launch until
    /// the first read of this one.
    private(set) var listedWatchID: UUID?
    private(set) var lastLoader: LoaderState?
    var listedLoader: LoaderState? {
        switch phase {
        case .checked(let state): state
        case .checking, .idle: lastLoader
        case .failed: nil
        }
    }

    /// What the watch on the list can do: what it reported (stub 73 and later) or the rules for its stub.
    var capabilities: Capabilities? { listedLoader?.capabilities }

    var isChecking: Bool {
        switch phase { case .idle, .checking: true; default: false }
    }

    /// The watch is connected and read now, not only kept from before.
    var isConnected: Bool { if case .checked = phase { true } else { false } }

    /// The last watch read runs figOS, which takes its own faces and none of the catalog's. Kept over launches and
    /// failed reads, so the Faces tab doesn't change with the connection.
    private(set) var runsFigos = UserDefaults.standard.bool(forKey: "runs-figos")

    /// When the last read began.
    private(set) var lastCheck: Date?
    /// When the watch on the list was last read, this launch or an earlier one.
    private(set) var lastRead: Date?
    /// A firmware was sent: the watch installs it and restarts, and is read every 20 s till it answers with it.
    private(set) var installing = false
    /// The store's `device` of the last watch read ("watch_pro_2", "watch_3_pro"), by its advertised name: it picks
    /// the firmware and App Loader records the Firmware page offers.
    private(set) var device = "watch_pro_2"
    /// The watch's advertised name, as last read.
    private(set) var name: String?

    /// The stock faces on the watch as last read (a stock session: the Watch tab, a face install or a change).
    private(set) var faces = FacesOnWatch()

    /// How many INFO requests the last read needed: from stub 73 only the slots whose app changed.
    private(set) var lastReadRequests: Int?

    /// This copy of the app: release or nightly, and for a nightly the kit and commits it was built from.
    let build: BuildInfo
    /// Where reads are kept between launches.
    private let cache: WatchCache
    /// Writes the widgets' snapshot and Siri's parameters after a read: the app's one `Watch` does, a test's doesn't.
    private let publishes: Bool

    init(cache: WatchCache = .shared, publishes: Bool = true, build: BuildInfo = .current) {
        (self.cache, self.publishes, self.build) = (cache, publishes, build)
        restore()
    }

    /// The widgets' snapshot and the App Shortcuts' parameters, after the watch changed.
    private func publish() {
        guard publishes else { return }
        WidgetSnapshot.save(from: self)
        // Siri's and Spotlight's phrases with an app or a face in them know the new ones
        FMCShortcuts.updateAppShortcutParameters()
    }

    /// The last watch read in an earlier launch, from the cache, so its apps and faces are listed before it connects.
    private func restore() {
        guard let saved = cache.lastWatch() else { return }
        listedWatchID = UUID(uuidString: saved.watchID)
        lastLoader = saved.loader
        device = saved.device
        name = saved.name
        lastRead = saved.lastRead
        faces = saved.faces ?? FacesOnWatch.legacy() ?? FacesOnWatch()
    }

    func didRead(_ state: LoaderState?, from watchID: UUID?) {
        listedWatchID = watchID
        lastLoader = state
        phase = .checked(state)
        runsFigos = state?.figos == true
        lastRead = .now
        if let watchID {
            cache.save(watchID: watchID.uuidString, state: state, device: device, name: name, faces: faces)
        }
        publish()
    }

    /// Reads the watch: stub, capabilities, the app list (only changed slots from stub 73), the App Loader. The lists
    /// keep their rows while it runs.
    func refresh() async {
        lastCheck = .now
        phase = .checking
        do {
            let (watchID, state) = try await read()
            AppOrder.shared.watch = watchID?.uuidString
            StoreApps.shared.selectWatch(watchID?.uuidString)
            if let state { StoreApps.shared.reconcilePages(state.figos ? [] : Array(state.apps.values)) }
            didRead(state, from: watchID)
            UserDefaults.standard.set(runsFigos, forKey: "runs-figos")
            Analytics.track("watch_connected", ["firmware": state == nil ? "stock" : "patched"])
            RPCListener.shared.update(state)
            // an order the watch refused with Busy, or lost to its firmware's own App Loader, goes now
            Task { await AppOrder.shared.send(self) }
            if publishes { AccessibilityNotification.Announcement(String(localized: "Watch connected")).post() }
        } catch {
            phase = .failed(error.localizedDescription)
            if publishes { AccessibilityNotification.Announcement(String(localized: "Couldn't connect to the watch")).post() }
            lastLoader = nil
            listedWatchID = nil
            publish()
        }
    }

    /// Shows a figOS face on the watch; the list follows figOS's OK, without another read.
    func show(_ face: FigosFace) async throws {
        try await FirmwareModel.showFigos(face: face.id)
        guard case .checked(var state?) = phase else { return }
        state.figosFaces = state.figosFaces?.map { FigosFace(id: $0.id, name: $0.name, active: $0.id == face.id) }
        phase = .checked(state)
        lastLoader = state
        publish()
    }

    /// The stock faces the watch reported, with the watch they came from; kept in the cache for that watch.
    func didReadFaces(_ faces: FacesOnWatch, from watchID: UUID?) {
        self.faces = faces
        if let watchID { cache.saveFaces(faces, watchID: watchID.uuidString, device: device) }
        publish()
    }

    /// Reads the stock faces off the watch. `bind`: when the saved key is missing or refused, bind (a popup on the
    /// watch, and Nothing X loses the watch, like an install); else that throws authFailed.
    func readFaces(bind: Bool) async throws { try await FaceInstall.read(bind: bind) }

    /// Shows the stock face `id` on the watch.
    func showFace(_ id: UInt32) async throws { try await FaceInstall.activate(id) }

    /// Takes the stock face `id` off the watch.
    func deleteFace(_ id: UInt32) async throws { try await FaceInstall.delete(id) }

    /// The RPC listener has the watch again after a drop (a restart, out of range): read it, so stub, loader and
    /// apps aren't the old ones. Not before the user's first read, not twice within 30 s, not during a restart wait;
    /// installs and flashes stop the listener, so none of them is running. Its own K session shares the link
    /// (WatchSession keeps the requests apart).
    func linkCameBack() {
        guard recheckDue(idle: phase == .idle, busy: phase == .checking || installing, last: lastCheck, now: .now) else { return }
        DevLog.shared.log("link back: reading the watch again")
        Task { await refresh() }
    }

    /// After a firmware is sent: every 20 s for up to 10 min, until the watch answers with `stub` (0: stock, no
    /// loader; nil: whatever a firmware from a file answers). true when it did (`cameBack`). `away`: the watch is known
    /// to have been gone since the firmware was sent.
    func awaitRestart(stub target: UInt32?, away: Bool = false) async -> Bool {
        let was = loader
        var away = away
        installing = true
        defer { installing = false }
        return await retry(every: .seconds(20), for: .seconds(600)) {
            await refresh()
            guard case .checked(let state) = phase else { away = true; return false }
            return cameBack(stub: target, was: was, now: state, away: away)
        }
    }

    private func read() async throws -> (UUID?, LoaderState?) {
        let link = BLELink()
        defer { link.disconnect() }
        let watchdog = Task {
            try await Task.sleep(for: .seconds(30))
            link.abort()
        }
        defer { watchdog.cancel() }
        try await link.connect()
        device = watchDevice(link.watchName)
        name = link.watchName
        let watchID = link.watchID
        let known = watchID.map { cache.headers(watchID: $0.uuidString) } ?? [:]
        let state: LoaderState? = try await WatchSession.shared.run {
            let (session, state) = try await WatchSession.open(link, known: known)
            guard var state, state.figos else { return state }
            // figOS's apps come from its console; unread (a stock popup over figOS, say), the list says so
            do {
                try await session.listen()
                state.figosApps = try await figosList(session)
            } catch {
                await DevLog.shared.log("figOS app list: \(error)")
                return state
            }
            do { state.figosFaces = try await figosFaces(session) } catch { await DevLog.shared.log("figOS faces: \(error)") }
            return state
        }
        lastReadRequests = state?.infoReads
        if let n = state?.infoReads { DevLog.shared.log("watch read: \(n) INFO requests, \(known.count) app headers kept") }
        return (watchID, state)
    }
}

/// The stock faces on a watch as its last a055 list said.
struct FacesOnWatch: Codable, Equatable, Sendable {
    /// The faces in the watch's carousel order, the photo face left out.
    var faces: [UInt32] = []
    /// Every entry of the list, which the header's active index counts in.
    var all: [UInt32] = []
    /// The list's header bytes in hex, space separated.
    var header = ""
    /// [faces, how many fit], the photo face not counted; nil when the watch's list may be cut.
    var room: [Int]?
    /// When the list was read.
    var date: Date?

    /// The face on screen: a055 byte 1 indexes the full list (cmf-watch-sdk docs/recon.md, "Stock watch faces").
    var active: UInt32? {
        guard let i = header.split(separator: " ").dropFirst().first.flatMap({ Int($0, radix: 16) }), all.indices.contains(i)
        else { return nil }
        return all[i]
    }

    /// The watch was full when read, or nil when the list may be cut or was never read.
    var isFull: Bool { room.map { $0.count == 2 && $0[0] >= $0[1] } ?? false }

    /// The faces as builds before the cache kept them (UserDefaults), once: the keys go after the move.
    static func legacy() -> FacesOnWatch? {
        let d = UserDefaults.standard
        guard let ids = d.array(forKey: "faces-on-watch") as? [UInt32] else { return nil }
        let faces = FacesOnWatch(faces: ids, all: d.array(forKey: "faces-on-watch-all") as? [UInt32] ?? ids,
                                 header: d.string(forKey: "faces-on-watch-header") ?? "",
                                 room: d.array(forKey: "faces-on-watch-room") as? [Int],
                                 date: d.object(forKey: "faces-on-watch-date") as? Date)
        for key in ["faces-on-watch", "faces-on-watch-all", "faces-on-watch-header", "faces-on-watch-room", "faces-on-watch-date"] {
            d.removeObject(forKey: key)
        }
        return faces
    }
}

#if DEBUG
extension Watch {
    /// Screenshots (`-firmware <state>`): the watch as if read, without Bluetooth.
    func demo(_ phase: Phase, installing: Bool = false) {
        self.phase = phase
        self.installing = installing
        if case .checked(let state) = phase { runsFigos = state?.figos == true; lastLoader = state }
        lastCheck = .now
    }
}
#endif

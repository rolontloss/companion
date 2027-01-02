import SwiftUI
import UIKit
import WireKit

/// Keep the selection with the watch that supplied the row, even while a refresh replaces the list.
struct AppRemoval: Sendable {
    let app: WatchApp
    let watchID: UUID?

    func matches(_ connectedID: UUID?, _ state: LoaderState?) -> Bool {
        guard let watchID, watchID == connectedID, let state, state.figos == app.figos,
              let slot = app.slot, let header = app.header, header.name == app.name else { return false }
        if state.figos {
            // A figOS slot is only a display index. The console removes by id.
            return state.figosApps?.contains {
                $0.id == app.name && $0.version == header.version && $0.bytes == header.size
            } == true
        }
        return header.kind == 0 && state.apps[slot] == header
    }
}

// Firmware: what the watch runs (the patched stub and the App Loader) against what fmc.tools publishes (`firmwares`,
// kinds `patched`, `custom`, `stock` and `loader`), checked right after each connect. The user picks the firmware;
// updates are offered within the line last installed from here (`firmwareLine`). The App Loader updates from here over
// K; a firmware goes over the stock OTA (WireKit Ota.swift, as fmc.tools' flashFirmware), from fmc.tools or from a file
// on the phone.

@MainActor @Observable final class FirmwareModel {
    static let shared = FirmwareModel()

    struct Release: Identifiable {
        /// `patched` (FMC), `custom` (Cinder and the like), `stock`, or `file` (`Picked`)
        let kind: String
        /// `firmwareLine`: a draft and its live record share one
        let line: String
        let name: String
        let version: String
        /// STUB_VERSION for the patched firmware
        let stub: Int
        let file: URL
        /// release notes, newest first (`firmwares.changelog`)
        var changelog: [Note] = []
        var id: String { "\(line) \(version)" }
        /// "1.0.0.73-wp2.9 · stub 9"; stock has no stub
        var label: String { stub > 0 ? String(localized: "\(version) · stub \(stub)") : version }
    }

    struct Note: Decodable, Hashable {
        let version: String
        /// the patched firmware's stub; none for the App Loader
        var stub: Int?
        let notes: String
    }

    struct Check {
        /// one per line, newest record first (a draft over the live one): patched, custom, then stock
        var firmwares: [Release] = []
        var loader: Release?
        /// the store's loader package: its CRC tells whether the watch has it, and it is what Update installs
        var loaderPackage: Data?
        var loaderHeader: PackageHeader?
    }

    /// A firmware image picked in Files. Its release is a line of its own, `file:<name>`, which no record of fmc.tools
    /// is on: nothing there shows as installed or as its update.
    struct Picked {
        let release: Release
        let image: Data
        let info: OtaImage
    }

    /// The firmware update, from Install to the watch answering with it. One step at a time, in `Step` order.
    enum Update: Equatable {
        /// 0…1 and the size in bytes, once the server sent the size
        case downloading(Double?, bytes: Int64?)
        case connecting
        /// The watch's own percent, once it reports one; `started` is when it did, for the time left.
        case sending(Int?, started: Date)
        /// Sent: the watch installs it and restarts by itself, and is read every 20 s till it answers with `stub`;
        /// nil, here and below, for a firmware from a file: nobody knows its stub.
        case restarting(stub: UInt32?, since: Date)
        case done(stub: UInt32?)
        /// Sent, but the watch hasn't answered with it in 10 minutes.
        case noAnswer(stub: UInt32?)
        case failed(Step, String)

        enum Step: Int, CaseIterable { case download, connect, send, restart }

        var step: Step {
            switch self {
            case .downloading: .download
            case .connecting: .connect
            case .sending: .send
            case .restarting, .done, .noAnswer: .restart
            case .failed(let step, _): step
            }
        }

        /// The phone does the work: leaving the screen or locking the phone would stop it.
        var holdsScreen: Bool {
            switch self { case .downloading, .connecting, .sending: true; default: false }
        }

        var running: Bool {
            if case .restarting = self { return true }
            return holdsScreen
        }

        /// From the watch's own percent: it skips what it has, so the rate is what counts.
        func left(at now: Date) -> Duration? {
            guard case .sending(let percent?, let started) = self, percent >= 2, percent < 100 else { return nil }
            return .seconds(now.timeIntervalSince(started) / Double(percent) * Double(100 - percent))
        }
    }

    private(set) var check: Check?
    private(set) var checking = false
    /// Bumped by each check: one that answers after a newer one began is dropped.
    private var generation = 0
    /// When the last check for updates answered.
    private(set) var checked: Date?
    private(set) var checkError: String?
    private(set) var update: Update? {
        didSet { showActivity() }
    }
    /// The Live Activity of the firmware update under way.
    @ObservationIgnored private var activity: InstallActivity?
    /// What `update` sends: Try Again sends it again.
    private(set) var updating: Release?
    /// The file to install: kept from picking it till it is sent or given up on, for Try Again.
    private(set) var picked: Picked?
    private(set) var readingFile = false
    /// Why the picked file can't be installed.
    var fileError: String?

    /// The line last installed from here. The watch can't tell FMC from Cinder: both are stock 1.0.0.73 with a stub,
    /// and only the stub number goes over BLE. None yet: the patched line, FMC, as before the choice.
    /// ponytail: one for every watch; per watch id if someone keeps two watches on different lines
    private(set) var installedLine = UserDefaults.standard.string(forKey: "firmware-line")
    /// The version last installed from here: a custom line's builds share a stub, so only this tells them apart.
    private(set) var installedVersion = UserDefaults.standard.string(forKey: "firmware-version")
    var line: String? { installedLine ?? check?.firmwares.first { $0.kind == "patched" }?.line }
    /// The file last installed from here, by its name.
    var installedFile: String? { installedLine.flatMap { $0.hasPrefix("file:") ? String($0.dropFirst(5)) : nil } }
    /// The newest release of that line: the only one Update offers.
    var firmware: Release? { check?.firmwares.first { $0.line == line } }
    /// The rest, each with Install: the other lines, and stock always (the page can't tell which stock version runs).
    var otherFirmwares: [Release] { check?.firmwares.filter { $0.line != line || $0.kind == "stock" } ?? [] }
    /// The App Loader install: 0…1 while it runs.
    private(set) var loaderProgress: Double?
    private(set) var loaderError: String?

    /// figOS brings its own App Loader in its image: the store's (FMC's) never replaces it, not for an update and not
    /// for the app order. ponytail: by the line's name; a record field if another firmware does the same
    var ownLoader: Bool { line == "custom:figOS" }

    /// The store has a loader for this watch (LoaderState.loaderUpdate). Not next to a firmware update that brings its
    /// own: one install does both.
    func loaderUpdate(_ state: LoaderState?) -> Bool {
        // figOS takes no App Loader (and no native apps): its apps are WebAssembly, installed through figOS
        if ownLoader || state?.figos == true { return false }
        if firmwareUpdate(state), let fw = firmware, fw.stub >= ownLoaderStub { return false }
        // the store's loader with the order the watch has in it: an order waiting on the phone is no loader update
        guard let state, let pkg = check?.loaderPackage, let store = parseHeader(pkg),
              let ordered = parseHeader(AppOrder.shared.patchedAsOnWatch(pkg)) else { return false }
        return state.loaderUpdate(store: store, ordered: ordered)
    }

    /// The installed line has a newer stub than the watch, or a custom line a newer build of the same stub. Newer, not
    /// other: with nightly builds off the line's release is older than the draft on the watch, and no update.
    func firmwareUpdate(_ state: LoaderState?) -> Bool {
        guard let state, let fw = firmware, fw.kind != "stock" else { return false }
        let stub = Int(state.stub.version)
        guard fw.stub == stub, fw.kind == "custom" else { return fw.stub > stub }
        // installed before the phone kept versions: a newer build when the line has more than one of this stub
        guard let installedVersion else { return fw.changelog.filter { $0.stub == stub }.count > 1 }
        return olderVersion(installedVersion, than: fw.version)
    }

    /// For the installed line, what the firmware update brings (the entries newer than the watch's stub), or with none
    /// on offer what the installed stub brought; the newest entry for another line or a stock watch.
    func firmwareNotes(_ fw: Release, _ state: LoaderState?) -> [Note] {
        let notes = fw.changelog
        guard let state, fw.line == line else { return Array(notes.prefix(1)) }
        let stub = Int(state.stub.version)
        guard firmwareUpdate(state) else { return notes.filter { $0.stub == stub } }
        let newer = notes.filter { ($0.stub ?? 0) > stub }
        return newer.isEmpty ? Array(notes.prefix { $0.version != installedVersion }) : newer
    }

    /// What a move to another line costs, ahead of the checklist: the stock apps under custom firmware, a restart loop
    /// on Watch 3 Pro faces under older firmware (fmc.tools' rollbackRisk). None for an update within the line.
    func switchWarnings(_ fw: Release, _ state: LoaderState?) -> [String] {
        var w: [String] = []
        if fw.kind == "custom", fw.line != line || state == nil {
            w.append(String(localized: "\(fw.name) is custom firmware: it hides most of the watch's stock apps, and the apps you install show in its app list. To get the stock apps back, install the patched firmware here."))
        }
        if fw.kind == "file" {
            w.append(String(localized: "Nobody has checked this firmware. It can leave the watch unable to start, and there may be no way to repair it. Install it only if you trust where it came from."))
        }
        // a file can be either, its stub is unknown
        if fw.kind == "stock" || fw.kind == "file" || fw.stub < Int(state?.stub.version ?? 0) {
            w.append(String(localized: "Before installing stock or older firmware, switch to a built-in face and delete Watch 3 Pro faces with animated or data widgets from the watch: older firmware can restart in a loop on them."))
        }
        return w
    }

    /// The newest entry: the update on offer, or the installed loader when it is the store's.
    /// ponytail: the watch reports only the loader's CRC, so an older installed loader shows nothing of its own;
    /// a `crc` per entry if that matters
    var loaderNotes: [Note] { Array(check?.loader?.changelog.prefix(1) ?? []) }

    func updates(_ state: LoaderState?) -> Int { (loaderUpdate(state) ? 1 : 0) + (firmwareUpdate(state) ? 1 : 0) }

    /// `account`: a tester's or moderator's sign-in also lists the drafts, as fmc.tools does (fmc_pocketbase's list rule
    /// decides); read again first, since its role can change on the site. `force`: over a check under way, which asked
    /// with the old role.
    func refresh(_ account: Account? = nil, force: Bool = false) async {
        if Self.demo != nil { return }
        guard force || !checking else { return }
        generation += 1
        let mine = generation
        checking = true
        defer { if mine == generation { checking = false } }
        await account?.restore()
        do {
            struct Page: Decodable { var items: [Record] }
            struct Record: Decodable { var id, collectionId, name, kind, version, image: String; var stub: Int; var published: Bool; var changelog: [Note]? }
            var url = Account.base.appending(path: "api/collections/firmwares/records")
            url.append(queryItems: [
                // the watch's own records: a Watch 3 Pro build is never offered to a Watch Pro 2, and the other way round
                .init(name: "filter", value: "device = '\(Watch.shared.device)' && (kind = 'patched' || kind = 'custom' || kind = 'stock' || kind = 'loader')"),
                // newest first by creation: a download bumps the live record's `updated`, which hid a draft
                .init(name: "sort", value: "-created"),
                .init(name: "fields", value: "id,collectionId,name,kind,version,image,stub,published,changelog"),
            ])
            var r = URLRequest(url: url)
            account?.authorize(&r)
            let (data, _) = try await URLSession.shared.data(for: r)
            let records = try JSONDecoder().decode(Page.self, from: data).items
            func release(_ r: Record) -> Release {
                Release(kind: r.kind, line: firmwareLine(kind: r.kind, name: r.name, version: r.version),
                        name: r.published || r.name.localizedCaseInsensitiveContains("draft") ? r.name : "\(r.name) (draft)", version: r.version, stub: r.stub,
                        file: Account.base.appending(path: "api/files/\(r.collectionId)/\(r.id)/\(r.image)"),
                        changelog: r.changelog ?? [])
            }
            // a record without an image (Cinder's live record before its first release) offers nothing
            var firmwares: [Release] = []
            for kind in ["patched", "custom", "stock"] {
                // stock newest version first; the others newest record first
                let ofKind = records.filter { $0.kind == kind && !$0.image.isEmpty }
                let ordered: [Record] = kind == "stock"
                    ? ofKind.sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
                    : ofKind
                for r in ordered {
                    let fw = release(r)
                    if !firmwares.contains(where: { $0.line == fw.line }) { firmwares.append(fw) }
                }
            }
            var c = Check(firmwares: firmwares, loader: records.first { $0.kind == "loader" }.map(release))
            if let loader = c.loader {
                let (pkg, _) = try await URLSession.shared.data(from: loader.file)
                c.loaderPackage = pkg
                c.loaderHeader = parseHeader(pkg)
            }
            guard mine == generation else { return }
            check = c
            checked = .now
            checkError = nil
        } catch {
            guard mine == generation else { return }
            checkError = String(localized: "Couldn't check for updates: \(error.localizedDescription)")
        }
    }

    /// Nightly builds on or off for the account, then the check again: its drafts come and go at once. Only the list
    /// changes, never the watch.
    func setNightly(_ on: Bool, _ account: Account) async throws {
        try await account.setNightly(on)
        await refresh(account, force: true)
    }

    /// Reads a firmware image picked in Files and checks it whole, before anything goes to the watch: an intact image
    /// for the board of the connected watch. Any version: the watch compares files, not versions, and going back to
    /// stock is the point. nil: `fileError` says why not.
    func pick(_ url: URL, _ watch: Watch) async -> Release? {
        guard !readingFile, !(update?.running ?? false) else { return nil }
        readingFile = true
        defer { readingFile = false }
        let name = url.lastPathComponent, device = watch.device
        do {
            let (image, info) = try await Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                // a video picked by mistake isn't read into memory
                if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > otaMaxBytes {
                    throw OtaError.notFlashable("too big")
                }
                let image = try Data(contentsOf: url)
                return (image, try inspectOtaFile(image, device: device))
            }.value
            let version = [info.version, info.versionCode.map { String(format: "0x%x", $0) }].compactMap(\.self).joined(separator: " · ")
            let fw = Release(kind: "file", line: "file:\(name)", name: name, version: version, stub: 0, file: url)
            picked = Picked(release: fw, image: image, info: info)
            return fw
        } catch OtaError.otherBoard(let board) {
            fileError = String(localized: "“\(name)” is firmware for the \(Self.watchTitle(otaDevice(board))), and the connected watch is a \(Self.watchTitle(device)). Nothing was sent to the watch.")
        } catch OtaError.notFlashable(let why) {
            fileError = String(localized: "“\(name)” isn't a whole firmware image for a CMF watch: it is another kind of file, damaged or cut short (\(why)). Nothing was sent to the watch.")
        } catch {
            fileError = String(localized: "Couldn't read “\(name)”: \(error.localizedDescription)")
        }
        return nil
    }

    /// The checklist was closed without an install: the image's memory goes.
    func dropPicked() {
        if update == nil { picked = nil }
    }

    static func watchTitle(_ device: String?) -> String { device == "watch_3_pro" ? "Watch 3 Pro" : "Watch Pro 2" }

    /// A release over the stock OTA, then the wait for the watch to come back with it. Not tied to a screen: it goes
    /// on if the user leaves the page. Once sent, its line is the one updates come from.
    func installFirmware(_ fw: Release, _ watch: Watch) async {
        guard !(update?.running ?? false) else { return }
        updating = fw
        do {
            try await send(fw)
        } catch {
            DevLog.shared.log("Firmware update failed: \(error.localizedDescription)")
            update = .failed(update?.step ?? .download, error.localizedDescription)
            return
        }
        DevLog.shared.log("Firmware sent: \(fw.line) \(fw.version)")
        Analytics.track("firmware_installed", ["kind": fw.kind])
        installedLine = fw.line
        UserDefaults.standard.set(fw.line, forKey: "firmware-line")
        installedVersion = fw.version
        UserDefaults.standard.set(fw.version, forKey: "firmware-version")
        picked = nil
        // stub 0: stock, the wait ends on a read with no loader
        await waitForRestart(watch, stub: fw.kind == "file" ? nil : UInt32(fw.stub))
    }

    /// Download, connect, send; a picked file is already here and checked. The image is checked before connecting and
    /// the watch's model before the stock session opens (ota-image.ts checkOtaTarget): nothing goes out for a refused
    /// one.
    private func send(_ fw: Release) async throws {
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }
        let image: Data, info: OtaImage
        if let picked, picked.release.id == fw.id {
            (image, info) = (picked.image, picked.info)
        } else {
            update = .downloading(nil, bytes: nil)
            image = try await Self.download(fw.file) { fraction, bytes in
                Task { @MainActor in
                    if case .downloading = self.update { self.update = .downloading(fraction, bytes: bytes) }
                }
            }
            // 57 MB of CRCs: off the main actor
            info = try await Task.detached { try inspectOtaImage(image) }.value
        }
        update = .connecting
        try await FaceInstall.session(before: { link in try checkOtaTarget(info, watchName: link.watchName) }) {
            session, _ in
            await MainActor.run { self.update = .sending(nil, started: .now) }
            try await session.flashFirmware(image) { p in
                Task { @MainActor in
                    guard case .sending(let old, let started) = self.update else { return }
                    self.update = .sending(p, started: old == nil ? .now : started)
                }
            }
        }
    }

    private func waitForRestart(_ watch: Watch, stub: UInt32?, away: Bool = false) async {
        update = .restarting(stub: stub, since: .now)
        if await watch.awaitRestart(stub: stub, away: away) {
            update = .done(stub: stub)
            DevLog.shared.log("Firmware installed: the watch answered with it")
        } else {
            update = .noAnswer(stub: stub)
        }
    }

    /// No answer in 10 minutes: read the watch for another 10.
    func waitAgain(_ watch: Watch) async {
        guard case .noAnswer(let stub) = update else { return }
        // long enough to have restarted: any answer is the watch back
        await waitForRestart(watch, stub: stub, away: true)
    }

    /// Done, failed or given up on: the page shows the releases again.
    func dismissUpdate() {
        if update?.running != true { update = nil; updating = nil; picked = nil }
    }

    /// A download that reports its progress, once the server sent the size.
    private static func download(_ url: URL, progress: @escaping @Sendable (Double, Int64) -> Void) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url, delegate: DownloadProgress(progress))
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        return data
    }

    /// One package over K (the loader or an app, into its own slot), with the RPC listener off meanwhile.
    static func install(_ pkg: Data, expectedWatch: UUID? = nil, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await k { session, watchID, _ in
            if let expectedWatch, expectedWatch != watchID {
                throw BLEError.failed(String(localized: "The watch or its apps have changed. Refresh the list and try again."))
            }
            _ = try await WireKit.install(session, package: pkg, progress: progress)
        }
    }

    static func remove(_ target: AppRemoval) async throws {
        try await k { session, watchID, state in
            var current = state
            if let watchID, watchID == target.watchID, current?.figos == true, target.app.figos {
                try await session.listen()
                current?.figosApps = try await figosList(session)
            }
            guard target.matches(watchID, current) else {
                throw BLEError.failed(String(localized: "The watch or its apps have changed. Refresh the list and try again."))
            }
            if target.app.figos {
                try await figosRemove(session, id: target.app.name)
            } else if let slot = target.app.slot {
                try await WireKit.remove(session, slot: slot)
            }
        }
    }

    /// A figOS app (kind 3) into 0xFB, then figOS's word on it: its id, or FigosError.notInstalled.
    static func installFigos(_ pkg: Data, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        try await k { s, _, _ in
            try await s.listen()
            return try await figosInstall(s, package: pkg, progress: progress)
        }
    }

    static func showFigos(face id: String) async throws {
        try await k { s, _, _ in
            try await s.listen()
            try await figosShow(s, face: id)
        }
    }

    /// One K session of its own; the services' listener holds K, so it is off meanwhile.
    static func k<T: Sendable>(_ body: @escaping @Sendable (KSession, UUID?, LoaderState?) async throws -> T) async throws -> T {
        RPCListener.shared.stop()
        defer { RPCListener.shared.resume() }
        let link = BLELink()
        defer { link.disconnect() }
        try await link.connect()
        return try await WatchSession.shared.run {
            let (session, state) = try await WatchSession.open(link)
            return try await body(session, link.watchID, state)
        }
    }

    /// Installs the store's App Loader over K, then reads the watch again.
    func updateLoader(_ watch: Watch) async {
        guard let store = check?.loaderPackage, loaderProgress == nil else { return }
        let (pkg, shipment) = AppOrder.shared.patched(store)
        loaderProgress = 0
        loaderError = nil
        defer { loaderProgress = nil }
        do {
            try await Self.install(pkg) { p in Task { @MainActor in self.loaderProgress = p } }
            DevLog.shared.log("App Loader installed (crc \(String(format: "%08x", parseHeader(pkg)?.crc ?? 0)))")
            Analytics.track("loader_installed")
            AppOrder.shared.sent(shipment)
            await watch.refresh()
        } catch InstallError.busy {
            // stub 6 takes the install behind a page and reloads it there (cmf-watch-sdk docs/abi-1.4.md): busy is
            // then only what is on screen
            loaderError = (watch.loader?.stub.version ?? 0) >= 6
                ? String(localized: "An app or the Apps menu is open on the watch. Go back to the watch face, then try again.")
                : String(localized: "The App Loader is running on the watch. Close the Apps menu and any running app, and remove the watch app pages and widgets you added, then try again. Patched firmware with stub 6 or later doesn't need this.")
        } catch {
            loaderError = String(localized: "Couldn't update the App Loader: \(error.localizedDescription)")
        }
    }

    /// One line for the Firmware row on the Watch tab.
    func status(_ state: LoaderState?) -> String? {
        switch update {
        case .downloading: return String(localized: "Downloading the update…")
        case .connecting: return String(localized: "Connecting to the watch…")
        case .sending(let p?, _): return String(localized: "Sending to the watch · \(p)%")
        case .sending: return String(localized: "Sending to the watch…")
        case .restarting: return String(localized: "Installing on the watch…")
        case .failed: return String(localized: "The update didn't finish")
        case .noAnswer: return String(localized: "The watch hasn't come back yet")
        case .done, nil: break
        }
        if loaderProgress != nil { return String(localized: "Updating the App Loader…") }
        return updates(state) > 0 ? String(localized: "Update available") : nil
    }
}

/// Reports a data task's bytes, at most once per percent.
private final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double, Int64) -> Void
    private var observation: NSKeyValueObservation?
    private var last = -1

    init(_ report: @escaping @Sendable (Double, Int64) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.observe(\.countOfBytesReceived) { [weak self] task, _ in
            let total = task.countOfBytesExpectedToReceive
            guard let self, total > 0 else { return }
            let fraction = Double(task.countOfBytesReceived) / Double(total)
            let percent = Int(fraction * 100)
            guard percent != last else { return }
            last = percent
            report(fraction, total)
        }
    }
}

struct FirmwareView: View {
    @Environment(Watch.self) private var watch
    @Environment(Account.self) private var account
    private var model = FirmwareModel.shared
    /// the other firmwares' rows, folded away until asked for
    @State private var othersOpen = false
    /// the release the checklist before an install is for
    @State private var preflight: FirmwareModel.Release? = FirmwareModel.demo == "confirm" ? FirmwareModel.shared.firmware
        : FirmwareModel.demo == "switch" ? FirmwareModel.shared.otherFirmwares.first { $0.kind == "custom" }
        : FirmwareModel.demo == "file" ? FirmwareModel.shared.picked?.release : nil
    @State private var picking = false
    @State private var notes: NotesSheet? = FirmwareModel.demo == "notes"
        ? FirmwareModel.shared.firmware.map { NotesSheet(notes: FirmwareModel.shared.firmwareNotes($0, Watch.shared.loader)) } : nil

    struct NotesSheet: Identifiable {
        let id = UUID()
        let notes: [FirmwareModel.Note]
    }

    var body: some View {
        let state = watch.loader
        List {
            Section { hero(state) }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 4, trailing: 20))
            if let update = model.update {
                // what to do next first, under the headline; the steps after it
                actions(update)
                steps(update)
            } else {
                if let fw = model.firmware, model.firmwareUpdate(state) || (state == nil && connected && fw.kind != "stock") {
                    firmwareCard(fw, state)
                }
                if let loader = model.check?.loader, model.loaderUpdate(state) || model.loaderProgress != nil || model.loaderError != nil {
                    loaderCard(loader, state)
                }
            }
            onWatch(state)
            if model.update == nil {
                otherFirmwares(state)
                fromFile
            }
            checkSection
        }
        .navigationTitle("Firmware")
        .navigationBarTitleDisplayMode(.inline)
        // the phone does the work till the firmware is sent: no way back by accident
        .navigationBarBackButtonHidden(model.update?.holdsScreen ?? false)
        .toolbar(model.update?.holdsScreen == true ? .hidden : .automatic, for: .tabBar)
        .animation(.default, value: model.update?.step)
        .animation(.default, value: model.update == nil)
        .sheet(item: $preflight, onDismiss: model.dropPicked) { fw in
            PreflightSheet(update: fw.kind != "file" && fw.line == model.line && watch.loader != nil,
                           file: fw.kind == "file" ? model.picked : nil,
                           warnings: model.switchWarnings(fw, watch.loader)) {
                Task { await model.installFirmware(fw, watch) }
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result { Task { preflight = await model.pick(url, watch) } }
        }
        .alert("Can't install this file", isPresented: Binding { model.fileError != nil } set: { if !$0 { model.fileError = nil } }) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.fileError ?? "")
        }
        .sheet(item: $notes) { notesSheet($0.notes) }
        .task { if model.check == nil { await model.refresh(account) } }
    }

    // MARK: The top of the page: the watch with its state on the screen

    @ViewBuilder private func hero(_ state: LoaderState?) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let h = heroContent(state, now: context.date)
            VStack(spacing: 14) {
                WatchFrame(side: 96) { WatchScreen(panel: h.panel) }
                    .padding(.vertical, 26)
                VStack(spacing: 4) {
                    Text(h.title).font(.title2.weight(.bold)).multilineTextAlignment(.center)
                    if let subtitle = h.subtitle {
                        Text(subtitle).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            .contentTransition(.numericText())
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func heroContent(_ state: LoaderState?, now: Date) -> (panel: WatchScreen.Panel, title: String, subtitle: String?) {
        if let update = model.update {
            switch update {
            case .downloading(let fraction, let bytes):
                let size = bytes.map { total in
                    String(localized: "\(Int64(Double(total) * (fraction ?? 0)).formatted(.byteCount(style: .file))) of \(total.formatted(.byteCount(style: .file)))")
                }
                return (.progress(fraction, icon: "arrow.down"), String(localized: "Downloading the update"),
                        size ?? String(localized: "From fmc.tools"))
            case .connecting:
                return (.spinner, String(localized: "Connecting to the watch"), String(localized: "Nothing X has to be closed for this."))
            case .sending(let percent, _):
                let detail: String
                if let left = update.left(at: now) {
                    detail = String(localized: "\(percent ?? 0)% · about \(left.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))) left")
                } else if let percent {
                    detail = "\(percent)%"
                } else {
                    detail = String(localized: "Waiting for the watch to start")
                }
                return (.progress(percent.map { Double($0) / 100 }, icon: nil), String(localized: "Sending to the watch"), detail)
            case .restarting:
                return (.spinner, String(localized: "Installing on the watch"),
                        String(localized: "The watch restarts by itself. This takes a few minutes."))
            case .done(nil):
                return (.symbol("checkmark", .fmcSuccess), String(localized: "The watch is back"),
                        String(localized: "It restarted after “\(model.updating?.name ?? "")” was sent. Check on the watch that it runs."))
            case .done(let stub?):
                return (.symbol("checkmark", .fmcSuccess), String(localized: "Firmware updated"),
                        stub == 0 ? String(localized: "The watch runs stock firmware now.") : String(localized: "The watch runs stub \(stub) now."))
            case .noAnswer:
                return (.symbol("questionmark", .fmcWarning), String(localized: "No answer from the watch"),
                        String(localized: "The firmware was sent, but the watch hasn't come back with it in 10 minutes."))
            case .failed(let step, let message):
                let title = switch step {
                case .download: String(localized: "Couldn't download the update")
                case .connect: String(localized: "Couldn't connect to the watch")
                case .send, .restart: String(localized: "Sending stopped")
                }
                return (.symbol("exclamationmark", .fmcDanger), title, message)
            }
        }
        if !connected {
            return (.symbol("antenna.radiowaves.left.and.right.slash", .white.opacity(0.6)), String(localized: "Not connected"),
                    String(localized: "Connect on the Watch tab to read the watch."))
        }
        if model.check == nil {
            return model.checking
                ? (.spinner, String(localized: "Checking for updates"), nil)
                : (.symbol("icloud.slash", .white.opacity(0.6)), String(localized: "Couldn't check for updates"), nil)
        }
        // the watch can't say which firmware it runs: the page goes by what was installed from here last
        if let file = model.installedFile, model.updates(state) == 0 {
            return (.symbol("doc.fill", .fmcAccent), String(localized: "Firmware from a file"), String(localized: "Last installed here: \(file)"))
        }
        guard let state else {
            return (.symbol("arrow.down", .fmcAccent), String(localized: "Stock firmware"),
                    String(localized: "Install the patched firmware to run apps on the watch."))
        }
        switch model.updates(state) {
        case 0:
            return (.symbol("checkmark", .fmcSuccess), String(localized: "Up to date"),
                    model.firmware.map { String(localized: "\($0.name) · stub \(state.stub.version)") }
                        ?? String(localized: "Patched firmware · stub \(state.stub.version)"))
        case 1:
            return (.symbol("arrow.down", .fmcAccent), String(localized: "Update available"),
                    model.firmwareUpdate(state) ? model.firmware.map { "\($0.name) \($0.version)" } : model.check?.loader.map { "\($0.name) \($0.version)" })
        default:
            return (.symbol("arrow.down", .fmcAccent), String(localized: "2 updates available"),
                    String(localized: "Firmware and App Loader"))
        }
    }

    // MARK: Releases on offer

    private func firmwareCard(_ fw: FirmwareModel.Release, _ state: LoaderState?) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                release(symbol: "cpu", fw.name, fw.label)
                notesPreview(model.firmwareNotes(fw, state))
                Button(state == nil ? "Install" : "Update Now") { preflight = fw }
                    .buttonStyle(.primary)
                    .disabled(model.loaderProgress != nil)
            }
            .padding(.vertical, 8)
        } footer: {
            Text("About 57 MB. The phone sends it over Bluetooth, then the watch installs it and restarts.")
        }
    }

    private func loaderCard(_ loader: FirmwareModel.Release, _ state: LoaderState?) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    release(symbol: "square.grid.3x3.fill", loader.name, loader.version)
                    Spacer(minLength: 8)
                    if let p = model.loaderProgress {
                        ProgressRing(value: p).frame(width: 28, height: 28)
                    } else if model.loaderUpdate(state) {
                        Button(state?.loader == nil ? "Install" : "Update") { Task { await model.updateLoader(watch) } }
                            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                            .fontWeight(.semibold)
                            .disabled(model.check?.loaderPackage == nil)
                    }
                }
                notesPreview(model.loaderNotes)
                if let error = model.loaderError { problem(error) }
            }
            .padding(.vertical, 8)
        } footer: {
            Text("About 54 KB, over Bluetooth in a few seconds. It runs the apps on the watch.")
        }
    }

    /// The firmware to switch to, one row a line: Cinder and the like, FMC from them, and stock.
    @ViewBuilder private func otherFirmwares(_ state: LoaderState?) -> some View {
        let others = model.otherFirmwares.filter { !(state == nil && $0.line == model.line && $0.kind != "stock") }
        if !others.isEmpty {
            Section {
                Button { withAnimation { othersOpen.toggle() } } label: {
                    HStack {
                        Text("Other Firmware")
                        Spacer()
                        Image(systemName: othersOpen ? "chevron.up" : "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if othersOpen {
                    ForEach(others) { fw in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(fw.name).font(.body.weight(.medium))
                                Text(fw.label).font(.subheadline).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            // its release notes, when it has any
                            .onTapGesture { if !fw.changelog.isEmpty { notes = NotesSheet(notes: model.firmwareNotes(fw, state)) } }
                            Button("Install") { preflight = fw }
                                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                                .fontWeight(.semibold)
                                .fixedSize()
                                .disabled(!connected || model.loaderProgress != nil)
                        }
                    }
                }
            } footer: {
                if othersOpen { Text("Installs over the same update. Updates then come for the firmware you installed last.") }
            }
        }
    }

    /// An image from Files: the user's own build, or a stock one to go back to.
    private var fromFile: some View {
        Section {
            Button { picking = true } label: {
                HStack {
                    Text("Install from File")
                    Spacer()
                    if model.readingFile { ProgressView() }
                }
            }
            .disabled(!connected || model.readingFile || model.loaderProgress != nil)
        } footer: {
            Text("A firmware image (.bin) for this watch: your own build, or a stock one to go back to.")
        }
    }

    private func release(symbol: String, _ name: String, _ version: String) -> some View {
        HStack(spacing: 12) {
            Badge(side: 44) { Image(systemName: symbol).font(.system(size: 20, weight: .semibold)) }
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline)
                Text(version).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    /// The first lines of what's new, and a way to all of it.
    @ViewBuilder private func notesPreview(_ notes: [FirmwareModel.Note]) -> some View {
        if let first = notes.first {
            VStack(alignment: .leading, spacing: 4) {
                Text(markdown(first.notes)).font(.subheadline).lineLimit(3)
                Button("More") { self.notes = NotesSheet(notes: notes) }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
            }
        }
    }

    // MARK: The update under way

    private func steps(_ update: FirmwareModel.Update) -> some View {
        Section {
            // a file is already on the phone
            ForEach(FirmwareModel.Update.Step.allCases.filter { $0 != .download || model.updating?.kind != "file" }, id: \.self) { step in
                StepRow(step: step, update: update)
            }
        } footer: {
            Text(tip(update))
        }
    }

    private func tip(_ update: FirmwareModel.Update) -> LocalizedStringKey {
        switch update {
        case .downloading, .connecting, .sending:
            "Keep this screen open and the phone next to the watch until the firmware is sent."
        case .restarting:
            "You can leave this screen: the Watch tab shows when the watch is back."
        case .done:
            "If Nothing X doesn't see the watch now, forget the watch in Bluetooth settings and add it again in Nothing X."
        case .noAnswer:
            "Look at the watch. If it shows the watch face, connect again on the Watch tab. If it's still installing, give it a few more minutes."
        case .failed(.download, _):
            "Check the internet connection, then try again."
        case .failed(.connect, _):
            "Close Nothing X (swipe it away in the app switcher) and keep the watch next to the phone, then try again."
        case .failed:
            "The watch keeps the firmware it has. Keep the phone next to the watch, then try again."
        }
    }

    @ViewBuilder private func actions(_ update: FirmwareModel.Update) -> some View {
        switch update {
        case .done:
            buttons { Button("Done") { model.dismissUpdate() }.buttonStyle(.primary) }
        case .failed(let step, _):
            buttons {
                Button("Try Again") {
                    // Nothing X back on the link is the usual reason a connect fails: the checklist again
                    guard let fw = model.updating else { return }
                    if step == .connect { preflight = fw } else { Task { await model.installFirmware(fw, watch) } }
                }
                .buttonStyle(.primary)
                Button("Not Now") { model.dismissUpdate() }.buttonStyle(.secondary)
            }
        case .noAnswer:
            buttons {
                Button("Wait Again") { Task { await model.waitAgain(watch) } }.buttonStyle(.primary)
                Button("Close") { model.dismissUpdate() }.buttonStyle(.secondary)
            }
        default:
            EmptyView()
        }
    }

    private func buttons(@ViewBuilder _ content: () -> some View) -> some View {
        Section {
            VStack(spacing: 10, content: content)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
        }
    }

    // MARK: What the watch runs

    private func onWatch(_ state: LoaderState?) -> some View {
        Section {
            LabeledContent("Firmware") {
                if watch.installing { Text("Installing…") }
                else if connected, model.installedFile != nil {
                    Text(state.map { String(localized: "From a file · stub \($0.stub.version)") } ?? String(localized: "From a file"))
                }
                else if let state { Text(state.figos ? "figOS · stub \(state.stub.version)" : "Patched · stub \(state.stub.version)") }
                else if connected { Text("Stock") }
                else { Text("—") }
            }
            // figOS has no App Loader: its apps install through figOS
            if state?.figos != true {
                LabeledContent("App Loader") {
                    if let l = state?.loader { Text(String(format: "%08x", l.crc)).monospaced() }
                    else if state != nil { Text("Not installed") }
                    else { Text("—") }
                }
            }
            // with nothing on offer, what the installed firmware brought
            if model.update == nil, model.updates(state) == 0, state != nil, let fw = model.firmware, !model.firmwareNotes(fw, state).isEmpty {
                Button { notes = NotesSheet(notes: model.firmwareNotes(fw, state)) } label: {
                    LabeledContent("What's New") {
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                }
                .tint(.primary)
            }
        } header: {
            Text("On the watch")
        }
    }

    private var checkSection: some View {
        Section {
            Button {
                Task { await model.refresh(account) }
            } label: {
                HStack {
                    Text("Check for Updates")
                    Spacer()
                    if model.checking { ProgressView() }
                }
            }
            .disabled(model.checking || (model.update?.running ?? false))
        } footer: {
            if let error = model.checkError {
                problem(error)
            } else if let checked = model.checked {
                Text("Checked \(checked.formatted(.relative(presentation: .named))).")
            }
        }
    }

    private func problem(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote)
            .foregroundStyle(Color.fmcDanger)
    }

    private func notesSheet(_ notes: [FirmwareModel.Note]) -> some View {
        NavigationStack {
            List {
                if notes.isEmpty { Text("No release notes for this version.").foregroundStyle(.secondary) }
                ForEach(notes, id: \.self) { n in
                    Section(n.version) { Text(markdown(n.notes)) }
                }
            }
            .navigationTitle("What's New")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { self.notes = nil } }
        }
        .presentationDetents([.medium, .large])
    }

    private func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    private var connected: Bool { if case .checked = watch.phase { true } else { false } }
}

/// What the watch's own screen shows in the page's top: a symbol, or how far the update is.
private struct WatchScreen: View {
    enum Panel {
        case symbol(String, Color)
        /// 0…1, or a spinner till there is one; `icon` in the middle instead of the percent
        case progress(Double?, icon: String?)
        case spinner
    }

    let panel: Panel

    var body: some View {
        ZStack {
            Color.black
            switch panel {
            case .symbol(let name, let color):
                Image(systemName: name)
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(color)
                    .transition(.scale.combined(with: .opacity))
            case .progress(let value, let icon):
                ProgressRing(value: value, lineWidth: 5, track: .white.opacity(0.18))
                    .padding(9)
                Group {
                    if let icon { Image(systemName: icon).font(.system(size: 24, weight: .bold)) }
                    else if let value { Text("\(Int(value * 100))%").font(.system(size: 22, weight: .bold, design: .rounded)) }
                }
                .foregroundStyle(.white)
                .contentTransition(.numericText())
            case .spinner:
                ProgressView().tint(.white).controlSize(.large)
            }
        }
    }
}

/// One step of the update: done, under way, failed or still to come.
private struct StepRow: View {
    let step: FirmwareModel.Update.Step
    let update: FirmwareModel.Update

    var body: some View {
        HStack(spacing: 14) {
            indicator.frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(current ? .semibold : .regular))
                    .foregroundStyle(step.rawValue > update.step.rawValue ? .secondary : .primary)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var current: Bool { step == update.step }

    @ViewBuilder private var indicator: some View {
        if step.rawValue < update.step.rawValue || (current && update == .done(stub: stub)) {
            Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(Color.fmcSuccess)
        } else if !current {
            Image(systemName: "circle").font(.title2).foregroundStyle(.quaternary)
        } else {
            switch update {
            case .failed: Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(Color.fmcDanger)
            case .noAnswer: Image(systemName: "exclamationmark.circle.fill").font(.title2).foregroundStyle(Color.fmcWarning)
            case .downloading(let f, _): ProgressRing(value: f)
            case .sending(let p, _): ProgressRing(value: p.map { Double($0) / 100 })
            default: ProgressView()
            }
        }
    }

    private var stub: UInt32? { if case .done(let s) = update { s } else { nil } }

    private var title: LocalizedStringKey {
        switch step {
        case .download: "Download"
        case .connect: "Connect to the watch"
        case .send: "Send to the watch"
        case .restart: "Install and restart"
        }
    }

    private var detail: LocalizedStringKey {
        switch step {
        case .download: "About 57 MB from fmc.tools"
        case .connect: "Over Bluetooth, with Nothing X closed"
        case .send: "The longest part"
        case .restart: "The watch does this by itself"
        }
    }
}

/// What to do before a firmware update, in place of an alert: one thing a line, and Install.
private struct PreflightSheet: View {
    /// an update within the installed line, not a switch or a first install
    let update: Bool
    /// the picked image, for a firmware from a file
    let file: FirmwareModel.Picked?
    /// what a switch costs (`switchWarnings`), first
    let warnings: [String]
    let install: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var height: CGFloat = 520

    var body: some View {
        // scrolls only where the list is taller than the screen: a small phone, large text
        ScrollView { content }
            .scrollBounceBehavior(.basedOnSize)
            .presentationDetents([.height(height)])
            .presentationDragIndicator(.visible)
            // opaque: the glass of a sheet takes the colour of the page's buttons behind it
            .presentationBackground(Color(.systemBackground))
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(update ? "Before you update" : "Before you install").font(.title2.weight(.bold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
            if let file {
                HStack(alignment: .top, spacing: 14) {
                    SettingsIcon(symbol: "doc.fill", color: .gray, side: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.release.name).font(.headline)
                        Text("Version: \(file.release.version)\nBoard: \(file.info.board) (\(FirmwareModel.watchTitle(otaDevice(file.info.board))))")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(warnings, id: \.self) { w in
                HStack(alignment: .top, spacing: 14) {
                    SettingsIcon(symbol: "exclamationmark.triangle.fill", color: .orange, side: 36)
                    Text(w).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                }
            }
            item("xmark.app.fill", .red, "Close Nothing X",
                 "Swipe it away in the app switcher. The watch talks to one app at a time.")
            item("battery.75percent", .green, "Charge the watch",
                 file == nil ? "Or leave it on the charger while it updates."
                     : "The watch takes no update below \(otaMinBattery)%. Or leave it on the charger while it updates.")
            item("iphone.radiowaves.left.and.right", .blue, "Keep the phone next to the watch",
                 "And this screen open until the firmware is sent.")
            VStack(spacing: 10) {
                Button("Install") {
                    dismiss()
                    install()
                }
                .buttonStyle(.primary)
                Button("Cancel") { dismiss() }.buttonStyle(.secondary)
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }

    private func item(_ symbol: String, _ color: Color, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            SettingsIcon(symbol: symbol, color: color, side: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension FirmwareModel {
    /// Mirrors `update` in the Live Activity: started with the download, ended when the watch answers or gives up.
    fileprivate func showActivity() {
        guard let update else { return }
        let step = switch update.step {
        case .download: String(localized: "Downloading")
        case .connect: String(localized: "Connecting")
        case .send: String(localized: "Sending")
        case .restart: String(localized: "Restarting")
        }
        if activity == nil, update.running {
            activity = InstallActivity.start(title: updating?.name ?? String(localized: "Firmware"), firmware: true, step: step)
        }
        switch update {
        case .downloading(let p, _): activity?.update(p, step: step)
        case .sending(let p, _): activity?.update(p.map { Double($0) / 100 }, step: step)
        case .connecting, .restarting: activity?.update(nil, step: step)
        case .done: activity?.end(true, step: String(localized: "Installed")); activity = nil
        case .noAnswer, .failed: activity?.end(false, step: String(localized: "Not installed")); activity = nil
        }
    }
}

extension FirmwareModel {
    /// DEBUG screenshots: the state `-firmware <state>` asks for; nil in Release.
    static let demo: String? = {
        #if DEBUG
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "-firmware"), i + 1 < a.count else { return nil }
        return a[i + 1]
        #else
        return nil
        #endif
    }()
}

#if DEBUG
/// Screenshots: `-firmware <state>` opens the Firmware page in that state with a made-up watch and releases, no
/// Bluetooth and no fmc.tools. States: `FirmwareModel.demoStates`.
extension FirmwareModel {
    static let demoStates = ["stock", "update", "uptodate", "confirm", "switch", "notes", "downloading", "connecting", "sending",
                             "progress", "installing", "done", "timeout", "failed", "failedconnect", "loader",
                             "loaderbusy", "checkfailed", "file", "fileinstalled", "filedone"]

    func startDemo(_ watch: Watch) {
        guard let demo = Self.demo else { return }
        var header = Data(count: 64)
        header.replaceSubrange(0..<4, with: Data("WP2A".utf8))
        header[6] = 1
        header.replaceSubrange(8..<14, with: Data("loader".utf8))
        header.replaceSubrange(48..<52, with: Data([0x11, 0x22, 0x33, 0x44]))
        let file = URL(string: "https://fmc.tools")!
        func fw(_ kind: String, _ name: String, _ version: String, _ stub: Int, _ changelog: [Note] = []) -> Release {
            Release(kind: kind, line: firmwareLine(kind: kind, name: name, version: version), name: name,
                    version: version, stub: stub, file: file, changelog: changelog)
        }
        check = Check(
            firmwares: [
                fw("patched", "Patched firmware", "1.0.0.73-wp2.9", 9, [
                    Note(version: "wp2.9", stub: 9, notes: "Widgets refresh twice as fast.\nThe Apps menu remembers where you left it.\nFixes a crash when a page app opened during a call."),
                    Note(version: "wp2.8", stub: 8, notes: "16 app slots instead of 8."),
                ]),
                fw("custom", "Cinder", "1.0.0.73-cinder.1", 10, [Note(version: "cinder.1", stub: 10, notes: "A launcher of its own.")]),
                fw("stock", "Stock firmware", "1.0.0.73", 0),
            ],
            loader: Release(kind: "loader", line: "loader", name: "App Loader", version: "1.4.2", stub: 0, file: file, changelog: [
                Note(version: "1.4.2", notes: "Apps open faster."),
            ]),
            loaderPackage: header, loaderHeader: parseHeader(header))
        checked = .now - 120
        let latest = LoaderState(stub: Stub(version: 9, abiMinor: 4), loader: parseHeader(header), apps: [:])
        var old = latest
        old.stub.version = 8
        old.loader?.crc = 0xA1B2C3D4
        let away = Watch.Phase.failed("The watch didn't answer.")
        watch.demo(.checked(demo == "uptodate" || demo == "done" ? latest : demo == "stock" ? nil : old))
        switch demo {
        case "downloading": update = .downloading(0.38, bytes: 57_120_000)
        case "connecting": update = .connecting
        case "sending": update = .sending(nil, started: .now)
        case "progress": update = .sending(42, started: .now - 260)
        case "installing": update = .restarting(stub: 9, since: .now - 40); watch.demo(away, installing: true)
        case "done": update = .done(stub: 9)
        case "timeout": update = .noAnswer(stub: 9); watch.demo(away)
        case "failed": update = .failed(.send, OtaError.stalled.localizedDescription)
        case "failedconnect": update = .failed(.connect, "The watch didn't answer.")
        case "loader": loaderProgress = 0.45
        case "loaderbusy": loaderError = String(localized: "An app or the Apps menu is open on the watch. Go back to the watch face, then try again.")
        case "checkfailed": checkError = String(localized: "Couldn't check for updates: \("The Internet connection appears to be offline.")")
        default: break
        }
        if update != nil { updating = firmware }
        guard demo.hasPrefix("file") else { return }
        let name = "MyFirmware-0x1003c.bin"
        let fw = Release(kind: "file", line: "file:\(name)", name: name, version: "1.00_2509131556 · 0x1003c", stub: 0, file: file)
        switch demo {
        case "file": picked = Picked(release: fw, image: Data(), info: OtaImage(board: otaBoard, version: "1.00_2509131556", versionCode: 0x1003C))
        case "filedone": (update, updating) = (.done(stub: nil), fw); fallthrough
        default:
            installedLine = fw.line // for this launch only
            watch.demo(.checked(LoaderState(stub: Stub(version: 13, abiMinor: 4), loader: nil, apps: [:], figos: true)))
        }
    }
}
#endif

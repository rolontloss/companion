import Foundation
import os
import WireKit

// A watchface onto the watch the way fmc.tools does it through Bluefy (fmc_frontend ble.ts connect, pair,
// authenticate, uploadWatchface). The stock session can't share the watch with Nothing X, so the user closes
// Nothing X first, and may have to add the watch to it again afterwards (fmc issue #27). The UI says so before
// every install (FMC-8, item 2: Egor's call, 2026-11-17).

enum FaceInstallError: LocalizedError {
    case refused(FaceRefusal), full, notAccepted, listCut, noFile

    var errorDescription: String? {
        switch self {
        case .refused(.aodWithoutPreview):
            String(localized: "The always-on screen of this face has no thumbnail. Faces like this made the screen flash on a watch. Open it in the editor on fmc.tools and install it from there.")
        case .refused(.imageTooBig(let w, let h)):
            String(localized: "An image of this face is \(w)×\(h) px. Over \(maxImageSide) px can make the watch restart in a loop.")
        case .refused(.screenOverBudget(let aod, let bytes)):
            aod ? String(localized: "The always-on screen of this face needs \(mb(bytes)) MB of the watch's memory, more than the \(mb(screenBudget)) MB a Watch 3 Pro holds: the watch would restart in a loop. Use fewer or smaller full-screen images in the editor on fmc.tools.")
                : String(localized: "The main screen of this face needs \(mb(bytes)) MB of the watch's memory, more than the \(mb(screenBudget)) MB a Watch 3 Pro holds: the watch would restart in a loop. Use fewer or smaller full-screen images in the editor on fmc.tools.")
        case .refused(.unknownWidget(let type)):
            String(localized: "This face has a widget of type \(type), which no supported watch knows. It can make a watch restart in a loop. Nothing was sent to the watch.")
        case .refused(.pro3Widget(let type)):
            String(localized: "This face has a Watch 3 Pro widget (type \(type)) that this watch's firmware can't draw: the watch would restart in a loop. On a Watch Pro 2, stub \(Int(pro2FacesStub)) or later from cmf-watch-sdk draws it. Nothing was sent to the watch.")
        case .refused(.pro2A8(let heavy?)):
            String(localized: "This face has A8 images, and converted for a Watch Pro 2 a screen needs \(mb(heavy)) MB, over the \(mb(pro2TestedBytes, digits: 2)) MB tested there: the watch could restart in a loop. Nothing was sent to the watch.")
        case .refused(.pro2A8(nil)):
            String(localized: "This face has A8 images, which haven't been tested on a Watch Pro 2. Open it in the editor on fmc.tools, use Export for Watch Pro 2 and install the exported file. Nothing was sent to the watch.")
        case .refused(.pro2Etc2(let bytes)):
            String(localized: "This face's ETC2 images need \(mb(bytes)) MB unpacked on a Watch Pro 2, over the \(mb(pro2TestedBytes, digits: 2)) MB tested there: the watch could restart in a loop. Nothing was sent to the watch.")
        case .refused(.unmeasurable):
            String(localized: "The app can't measure how much memory this face needs, and too much makes a Watch 3 Pro restart in a loop. Nothing was sent to the watch.")
        case .refused: String(localized: "This file is not a watch face.")
        case .full: String(localized: "The watch is full. Delete a face on the watch (long press the face, swipe one up) and try again.")
        case .notAccepted: String(localized: "The watch didn't accept the face. Keep the phone close to the watch and try again.")
        case .listCut: String(localized: "This watch has more faces than it can report, so the app can't switch them without losing some. Switch the face on the watch.")
        case .noFile: String(localized: "This watch face has no file.")
        }
    }

    /// The site's `toFixed(1)` of megabytes, in the user's locale.
    private func mb(_ bytes: Int, digits: Int = 1) -> String {
        (Double(bytes) / 1e6).formatted(.number.precision(.fractionLength(digits)))
    }
}

/// A dial on the watch. `index`: its place in the watch's own carousel, the only handle on a dial nobody named.
struct DialSlot: Identifiable {
    let id: UInt32, index: Int
    /// The watch only reports ids: faces this app installed keep their name, stock ones are named from fmc.tools'
    /// stock-dials.json, Nothing X gallery ones have nothing to go on.
    var label: String {
        UserDefaults.standard.string(forKey: "dial-name-\(id)") ?? Self.stock[id] ?? String(localized: "Face \(index + 1)")
    }

    /// The preview of a face this app installed (a draft that is in no list now, or a face since deleted).
    var savedPreview: URL? { UserDefaults.standard.url(forKey: "dial-preview-\(id)") }

    /// An FMC catalog face, from this app or from fmc.tools: its dial id is `dialId(record id)`.
    @MainActor func face(in catalog: Catalog) -> DialFace? { catalog.dials[id] }

    /// fmc_frontend modules/device/lib/stock-dials.json: id → name of the factory and Nothing gallery faces.
    static let stock: [UInt32: String] = {
        struct Entry: Decodable { var name: String }
        guard let url = Bundle.main.url(forResource: "stock-dials", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let map = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: map.compactMap { k, v in UInt32(k).map { ($0, v.name) } })
    }()
}

enum FaceInstall {
    /// The file and the gate's verdict: nothing goes to the watch before the user has seen it.
    static func fetch(_ face: Watchface) async throws -> (Data, FaceVerdict) {
        guard let url = face.binURL else { throw FaceInstallError.noFile }
        let (bin, _) = try await URLSession.shared.data(from: url)
        let verdict = checkFace(bin)
        if case .refuse(let why) = verdict { throw FaceInstallError.refused(why) }
        return (bin, verdict)
    }

    /// `fitForWatch` for the watch on the line, then the gate again with its model (ble.model.ts flashFx): a Watch 3
    /// Pro gets its heaviest images as ETC2, or a refusal for a screen that still doesn't fit. Seconds on a heavy
    /// face: off the main thread. Then `watchCompat`: widgets and formats this watch's firmware can't take, asking a
    /// Watch Pro 2 for its stub only when the answer depends on it. Returns the file to send and how many images went
    /// ETC2.
    @MainActor static func fit(_ bin: Data, link: BLELink) async throws -> (Data, Int) {
        let w3 = isWatch3Pro(link.watchName)
        let (out, compressed) = try await Task.detached(priority: .userInitiated) {
            let (out, compressed) = try fitForWatch(bin, watch3Pro: w3)
            if case .refuse(let why) = checkFace(out, watch3Pro: w3) { throw FaceInstallError.refused(why) }
            return (out, compressed)
        }.value
        if let why = await watchCompat(out, device: watchDevice(link.watchName), stub: { await stub(link) }) {
            throw FaceInstallError.refused(why)
        }
        return (out, compressed)
    }

    /// The stub's release over K on `link`; nil when it doesn't answer, as on stock firmware.
    @MainActor private static func stub(_ link: BLELink) async -> UInt32? {
        try? await KLock.shared.run { try await WatchModel.open(link).1?.stub.version }
    }

    /// Connects and opens a stock session (a new bind only when the saved key is refused, and `bind` allows one:
    /// it pops up on the watch), then `body`. `before` sees the link before anything is sent: it can still refuse.
    @MainActor static func session<T>(bind: Bool = true, before: @MainActor (BLELink) async throws -> Void = { _ in },
                                      _ body: (StockSession, BLELink) async throws -> T) async throws -> T {
        try await connected { link in
            try await before(link)
            return try await body(stockSession(link, bind: bind), link)
        }
    }

    /// `session` on a link `connected` already holds.
    @MainActor static func session<T>(bind: Bool, on link: BLELink,
                                      _ body: (StockSession, BLELink) async throws -> T) async throws -> T {
        try await body(stockSession(link, bind: bind), link)
    }

    /// A link of its own to the watch for `body`, the RPC listener paused meanwhile (a stock session binds the watch,
    /// and replies carry no request id).
    @MainActor static func connected<T>(_ body: @MainActor (BLELink) async throws -> T) async throws -> T {
        RPCListener.shared.stop()
        defer { RPCListener.shared.resume() }
        let link = BLELink()
        defer { link.disconnect() }
        let watchdog = Task {
            try await Task.sleep(for: .seconds(30))
            link.abort()
        }
        try await link.connect(scan: true)
        watchdog.cancel()
        return try await body(link)
    }

    /// The stock session on `link` (see `session`).
    @MainActor private static func stockSession(_ link: BLELink, bind: Bool) async throws -> StockSession {
        let watch = link.watchID?.uuidString ?? ""
        var secret = Keychain.get("k-\(watch)")
        if secret == nil {
            secret = try await KSession.open(link: link, register: false).secretHex
            Keychain.set("k-\(watch)", secret)
        }
        let session = StockSession(link: link)
        let saved = Keychain.get("stock-\(watch)").flatMap(Data.init(hex:))
        do {
            guard let saved else { throw UploadError.authFailed }
            try await session.authenticate(k1: saved)
        } catch UploadError.authFailed where bind, WireError.timeout where bind {
            // no key yet, or the watch was bound again since (Nothing X, a reset): bind, as the site does
            let k1 = try await session.pair(secret: Data(hex: secret ?? "") ?? Data())
            Keychain.set("stock-\(watch)", k1.map { String(format: "%02x", $0) }.joined())
        }
        return session
    }

    /// What the Watch tab shows and `knownFull` goes by. nil: the watch didn't say, the last read stays.
    @MainActor private static func remember(_ dials: DialList?, watch3Pro: Bool) {
        guard let dials else { return }
        let header = dials.header.map { String(format: "%02x", $0) }.joined(separator: " ")
        Logger(subsystem: "tools.fmc.companion", category: "dials")
            .notice("a055 header \(header, privacy: .public), \(dials.entries.count) listed")
        let d = UserDefaults.standard
        d.set(dials.faces, forKey: "faces-on-watch")
        d.set(dials.entries, forKey: "faces-on-watch-all")
        d.set(Date(), forKey: "faces-on-watch-date")
        // no count for a list that may be cut
        d.set(dials.cut ? nil : [dials.faces.count, dialCapacity(watch3Pro: watch3Pro)], forKey: "faces-on-watch-room")
        d.set(header, forKey: "faces-on-watch-header")
    }

    /// Reads the dials off the watch for the Watch tab. `bind`: when the saved key is missing or refused, bind
    /// (a popup on the watch, and Nothing X loses the watch, like an install); else that throws authFailed.
    @MainActor static func read(bind: Bool) async throws {
        try await session(bind: bind) { session, link in
            remember(await session.installedDials(), watch3Pro: isWatch3Pro(link.watchName))
        }
    }

    /// The face on screen, from the last read: a055 byte 1 indexes the full list.
    static var activeDial: UInt32? {
        let all = UserDefaults.standard.array(forKey: "faces-on-watch-all") as? [UInt32] ?? []
        let header = UserDefaults.standard.string(forKey: "faces-on-watch-header") ?? ""
        guard let i = header.split(separator: " ").dropFirst().first.flatMap({ Int($0, radix: 16) }), all.indices.contains(i)
        else { return nil }
        return all[i]
    }

    /// Shows `id` on the watch.
    @MainActor static func activate(_ id: UInt32) async throws {
        try await edit { session, dials in
            if let i = dials.entries.firstIndex(of: id) { try await session.setDials(dials.entries, active: i) }
        }
    }

    /// Takes `id` off the watch; the face on screen stays, or the first one if it was that. A downloaded face's
    /// file goes at the watch's next boot or upload; built-in faces stay on it, unlisted.
    @MainActor static func delete(_ id: UInt32) async throws {
        try await edit { session, _ in try await session.removeDial(id) }
    }

    /// Reads the list, makes the change, saves what the watch reports after it.
    /// A user's own action, like an install: a refused key binds again (the popup on the watch).
    @MainActor private static func edit(_ change: (StockSession, DialList) async throws -> Void) async throws {
        try await session { session, link in
            guard let dials = await session.installedDials() else { throw WireError.timeout("no a055") }
            do {
                try await change(session, dials)
            } catch UploadError.listCut {
                throw FaceInstallError.listCut
            } catch UploadError.rejected {
                throw FaceInstallError.notAccepted
            }
            remember(await session.dials, watch3Pro: isWatch3Pro(link.watchName))
        }
    }

    /// The dials to pick from before connecting: the watch was full when last read and this face isn't on it.
    /// nil: room, or never read; the install finds out on the watch.
    static func knownFull(seed: String) -> [DialSlot]? {
        let ids = UserDefaults.standard.array(forKey: "faces-on-watch") as? [UInt32] ?? []
        guard let room = UserDefaults.standard.array(forKey: "faces-on-watch-room") as? [Int], room.count == 2,
              room[0] >= room[1], !ids.contains(dialId(seed)) else { return nil }
        return slots(ids)
    }

    private static func slots(_ ids: [UInt32]) -> [DialSlot] { ids.enumerated().map { DialSlot(id: $1, index: $0) } }

    /// Uploads `bin`, fitted to the watch first (`fit`). `slot`: the dial to replace, picked before connecting
    /// (`knownFull`); `pick`: the watch is full and nothing was picked yet, which dial goes; nil cancels the install.
    /// Returns how many images were compressed to fit the watch's memory.
    @discardableResult
    @MainActor static func install(_ file: Data, seed: String, name: String, slot preset: UInt32? = nil,
                                   pick: @MainActor ([DialSlot]) async -> UInt32?,
                                   progress: @escaping @Sendable (Int) -> Void) async throws -> Int {
        var bin = file, compressed = 0
        try await session(before: { link in (bin, compressed) = try await fit(file, link: link) }) { session, link in
            let w3 = isWatch3Pro(link.watchName)
            let dials = await session.installedDials()
            // which dial to replace (ble.ts NoFreeSlotError, slot-dialog.svelte)
            func ask() async throws -> UInt32 {
                guard let picked = await pick(slots(await session.dials?.faces ?? [])) else { throw CancellationError() }
                return picked
            }
            // full and not a re-install of this face: ask before sending anything. A pick made from the last read
            // stands only while the watch is still full and has that dial
            var slot: UInt32?
            if let dials, dials.full(watch3Pro: w3), !dials.entries.contains(dialId(seed)) {
                if let preset, dials.faces.contains(preset) { slot = preset } else { slot = try await ask() }
            }
            func send() async throws -> UInt32 {
                try await installFace(session, bin, seed: seed, watch3Pro: w3, slot: slot, progress: progress)
            }
            do {
                let id: UInt32
                do {
                    id = try await send()
                } catch UploadError.noFreeSlot where slot == nil {
                    // the list was missing, or too long to tell: the watch had to say it
                    slot = try await ask()
                    id = try await send()
                }
                UserDefaults.standard.set(name, forKey: "dial-name-\(id)")
            } catch {
                // a face may have gone before the failure: show what is there now
                remember(try? await session.readDials(), watch3Pro: w3)
                switch error {
                case UploadError.noFreeSlot: throw FaceInstallError.full
                case UploadError.rejected: throw FaceInstallError.notAccepted
                default: throw error
                }
            }
            remember(try? await session.readDials(), watch3Pro: w3)
        }
        return compressed
    }
}

extension Data {
    init?(hex: String) {
        guard hex.count % 2 == 0 else { return nil }
        var d = Data()
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            guard let b = UInt8(hex[i..<j], radix: 16) else { return nil }
            d.append(b)
            i = j
        }
        self = d
    }
}

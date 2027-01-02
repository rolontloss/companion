import Foundation
import SwiftData
import WireKit

/// A watch as the phone last read it: what its stub reported, its App Loader and its stock faces.
@Model final class CachedWatch {
    /// CoreBluetooth's id of the watch (`BLELink.watchID`).
    @Attribute(.unique) var watchID: String
    var device: String
    var name: String?
    var lastRead: Date
    /// false: stock firmware, no stub answered.
    var patched: Bool
    var stubVersion: Int
    var stubABIMinor: Int?
    var stubModel: Int
    var figos: Bool
    var ownLoader: Bool
    /// `Capabilities`, JSON.
    var capabilities: Data?
    /// The App Loader's header, JSON; nil when the watch has none.
    var loaderHeader: Data?
    /// `FacesOnWatch`, JSON; nil until a stock session read them.
    var faces: Data?
    @Relationship(deleteRule: .cascade, inverse: \CachedApp.watch) var apps: [CachedApp] = []

    init(watchID: String, device: String, lastRead: Date) {
        (self.watchID, self.device, self.lastRead) = (watchID, device, lastRead)
        (patched, stubVersion, stubModel, figos, ownLoader) = (false, 0, Int(modelWp2), false, false)
    }
}

/// An app in one slot of a cached watch: its package header, whose CRC LIST compares.
@Model final class CachedApp {
    var slot: Int
    var kind: Int
    var name: String
    var version: Int
    var crc: Int
    var size: Int
    var watch: CachedWatch?

    init(slot: Int, header: PackageHeader) {
        (self.slot, kind, name) = (slot, header.kind, header.name)
        (version, crc, size) = (Int(header.version), Int(header.crc), Int(header.size))
    }

    var header: PackageHeader {
        PackageHeader(kind: kind, name: name, version: UInt32(truncatingIfNeeded: version),
                      crc: UInt32(truncatingIfNeeded: crc), size: UInt32(truncatingIfNeeded: size))
    }
}

/// What the cache gives back for the watch read last.
struct SavedWatch {
    var watchID: String
    var device: String
    var name: String?
    var lastRead: Date
    var loader: LoaderState?
    var faces: FacesOnWatch?
}

/// The phone's copy of each watch it read, in SwiftData in the app's container. An optimization, never the truth: a connect
/// always asks the watch, and a slot whose CRC differs is read again.
@MainActor final class WatchCache {
    static let shared = WatchCache()

    let container: ModelContainer
    private var context: ModelContext { container.mainContext }

    init(inMemory: Bool = false) {
        let schema = Schema([CachedWatch.self, CachedApp.self])
        let config = inMemory ? ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            : ModelConfiguration("WatchCache", schema: schema, groupContainer: .none)
        if let container = try? ModelContainer(for: schema, configurations: config) {
            self.container = container
        } else {
            // a store this build can't open: start empty rather than not at all
            container = try! ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        }
    }

    private func record(_ watchID: String) -> CachedWatch? {
        var fetch = FetchDescriptor<CachedWatch>(predicate: #Predicate { $0.watchID == watchID })
        fetch.fetchLimit = 1
        return try? context.fetch(fetch).first
    }

    /// The app headers kept for `watchID`, by slot: what `readLoader` skips INFO for when LIST reports the same CRC.
    func headers(watchID: String) -> [Int: PackageHeader] {
        guard let watch = record(watchID) else { return [:] }
        return Dictionary(watch.apps.map { ($0.slot, $0.header) }, uniquingKeysWith: { a, _ in a })
    }

    /// The watch read most recently, with what was read.
    func lastWatch() -> SavedWatch? {
        var fetch = FetchDescriptor<CachedWatch>(sortBy: [SortDescriptor(\.lastRead, order: .reverse)])
        fetch.fetchLimit = 1
        guard let w = (try? context.fetch(fetch))?.first else { return nil }
        var loader: LoaderState?
        if w.patched {
            let stub = Stub(version: UInt32(w.stubVersion), abiMinor: w.stubABIMinor.map { UInt8($0) }, model: UInt8(w.stubModel))
            let caps = w.capabilities.flatMap { try? JSONDecoder().decode(Capabilities.self, from: $0) }
            let header = w.loaderHeader.flatMap { try? JSONDecoder().decode(HeaderRecord.self, from: $0) }?.header
            loader = LoaderState(stub: stub, loader: header, apps: Dictionary(w.apps.map { ($0.slot, $0.header) }, uniquingKeysWith: { a, _ in a }),
                                 capabilities: caps, figos: w.figos, ownLoader: w.ownLoader)
        }
        let faces = w.faces.flatMap { try? JSONDecoder().decode(FacesOnWatch.self, from: $0) }
        return SavedWatch(watchID: w.watchID, device: w.device, name: w.name, lastRead: w.lastRead, loader: loader, faces: faces)
    }

    /// Keeps a read of `watchID`: its stub, capabilities, loader and apps replace the ones kept before.
    func save(watchID: String, state: LoaderState?, device: String, name: String?, faces: FacesOnWatch) {
        let w = record(watchID) ?? {
            let w = CachedWatch(watchID: watchID, device: device, lastRead: .now)
            context.insert(w)
            return w
        }()
        w.device = device
        w.name = name
        w.lastRead = .now
        w.patched = state != nil
        if let state {
            w.stubVersion = Int(state.stub.version)
            w.stubABIMinor = state.stub.abiMinor.map { Int($0) }
            w.stubModel = Int(state.stub.model)
            w.figos = state.figos
            w.ownLoader = state.ownLoader
            w.capabilities = try? JSONEncoder().encode(state.capabilities)
            w.loaderHeader = state.loader.flatMap { try? JSONEncoder().encode(HeaderRecord($0)) }
        }
        for app in w.apps { context.delete(app) }
        w.apps = (state?.apps ?? [:]).map { CachedApp(slot: $0.key, header: $0.value) }
        if w.faces == nil, !faces.faces.isEmpty { w.faces = try? JSONEncoder().encode(faces) }
        try? context.save()
    }

    /// Keeps the stock faces `watchID` reported.
    func saveFaces(_ faces: FacesOnWatch, watchID: String, device: String) {
        let w = record(watchID) ?? {
            let w = CachedWatch(watchID: watchID, device: device, lastRead: .now)
            context.insert(w)
            return w
        }()
        w.faces = try? JSONEncoder().encode(faces)
        try? context.save()
    }
}

/// `PackageHeader` as JSON.
private struct HeaderRecord: Codable {
    var kind: Int, name: String, version: UInt32, crc: UInt32, size: UInt32
    init(_ h: PackageHeader) { (kind, name, version, crc, size) = (h.kind, h.name, h.version, h.crc, h.size) }
    var header: PackageHeader { PackageHeader(kind: kind, name: name, version: version, crc: crc, size: size) }
}

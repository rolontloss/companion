import Foundation

// What the App Loader keeps on the watch, read only: the stub's release, the loader and the app in each slot
// (fmc_frontend device/lib ble.ts readWp2, wp2.ts; cmf-watch-sdk docs/abi-1.4.md "Stub version").

/// INFO for this slot answers the stub's release instead of a header (stub 2+).
public let stubSlot: UInt8 = 0xFE

/// INFO for this slot answers the apps' volume in res_e (stub 37+, cmf-watch-sdk nand2.rs): 2 = mounted. Such a
/// firmware (Ember and Cinder on a Watch Pro 2) carries its own App Loader and puts it over an older one at every boot.
let volumeSlot: UInt8 = 0xFA, volumeMounted: UInt8 = 2

/// From this stub on every firmware but figOS brings its own App Loader, on both watches (cmf-watch-sdk bundled.rs).
public let ownLoaderStub = 58

/// The stub's model byte (StubVersion reply byte 6; a Watch Pro 2 stub sends none).
public let modelWp2: UInt8 = 1, modelWp3: UInt8 = 2

public struct Stub: Equatable, Sendable {
    /// 1 for every stub from before the release was readable.
    public var version: UInt32
    /// The highest package abi_minor it takes; nil on stub 1.
    public var abiMinor: UInt8?
    /// modelWp2 or modelWp3.
    public var model: UInt8

    public init(version: UInt32, abiMinor: UInt8?, model: UInt8 = modelWp2) {
        (self.version, self.abiMinor, self.model) = (version, abiMinor, model)
    }
}

public struct LoaderState: Equatable, Sendable {
    public var stub: Stub
    public var loader: PackageHeader?
    /// slot → app
    public var apps: [Int: PackageHeader]
    /// What the watch can do: as it says it (stub 73), else by the stub number.
    public var capabilities: Capabilities
    /// How many app slots the watch has.
    public var slots: Int { capabilities.appSlots }
    /// figOS runs on the watch (INFO 0xFC): no loader, no native apps; its apps are in `figosApps`.
    public var figos: Bool
    /// The firmware brings its own App Loader (`ownLoaderStub`, `volumeSlot`).
    public var ownLoader: Bool
    /// figOS's `app list`; nil until read (or when it couldn't be).
    public var figosApps: [FigosApp]?
    /// figOS's `faces`; nil until read, and on a figOS that doesn't know the command.
    public var figosFaces: [FigosFace]?
    /// How many app headers the read asked INFO for: from stub 73 only the slots whose app changed. 0 when not counted.
    public var infoReads = 0

    public init(stub: Stub, loader: PackageHeader?, apps: [Int: PackageHeader], capabilities: Capabilities? = nil,
                figos: Bool = false, ownLoader: Bool = false, figosApps: [FigosApp]? = nil, figosFaces: [FigosFace]? = nil) {
        (self.stub, self.loader, self.apps, self.figos) = (stub, loader, apps, figos)
        self.capabilities = capabilities ?? .derived(stub: stub.version, model: stub.model)
        (self.ownLoader, self.figosApps, self.figosFaces) = (ownLoader, figosApps, figosFaces)
    }

    /// The store has a loader for this watch. `store`: its header; `ordered`: the same with the phone's app order in.
    /// Never an older version: a firmware with its own newer one would put that back at the next boot. With a loader of
    /// its own only a newer version counts, as another build of the same one is no update there.
    public func loaderUpdate(store: PackageHeader, ordered: PackageHeader) -> Bool {
        guard let loader else { return true }
        if store.version != loader.version { return store.version > loader.version }
        return !ownLoader && loader.crc != store.crc && loader.crc != ordered.crc
    }

    /// The watch has the store's build without the phone's app order: its firmware put its own copy in.
    public func orderLost(store: PackageHeader, ordered: PackageHeader) -> Bool {
        loader?.crc == store.crc && store.crc != ordered.crc
    }
}

/// `status ‖ version:u32le ‖ abi_minor [‖ model]`; an older stub reads 0xFE as a bad slot (`01`).
public func parseStubReply(_ r: Data) -> Stub? {
    if r.first == Status.badRequest.rawValue { return Stub(version: 1, abiMinor: nil) }
    guard r.count == 6 || r.count == 7, r.first == Status.ok.rawValue else { return nil }
    let model = r.count == 7 ? r[r.startIndex + 6] : modelWp2
    guard model == modelWp2 || model == modelWp3 else { return nil }
    return Stub(version: r.le(UInt32.self, at: 1), abiMinor: r[r.startIndex + 5], model: model)
}

/// nil: no stub answered (stock firmware, or a stub without K, anything before fw-wp2.bin of 2026-11-13).
/// INFO only reads headers; it also drops an install the stub had open, and nothing here opens one.
/// `known`: the app headers the phone kept from its last read of this watch. From stub 73 LIST says each slot's CRC and
/// only a changed slot gets an INFO; an older stub gets an INFO per slot.
public func readLoader(_ s: Requester, probe: Duration = .milliseconds(2500), known: [Int: PackageHeader] = [:])
    async throws -> LoaderState? {
    let reply: Data
    do {
        // a stub answers at once; stock stays silent
        reply = try await s.call(Cmd.info, Data([stubSlot]), timeout: probe)
    } catch WireError.timeout {
        return nil
    }
    guard let stub = parseStubReply(reply) else { throw WireError.refused(reply.first ?? 0xFF) }
    func read(_ slot: Int) async throws -> PackageHeader? {
        let r = try await s.call(Cmd.info, Data([UInt8(slot)]), timeout: .seconds(4))
        return r.first == Status.ok.rawValue ? parseHeader(Data(r.dropFirst())) : nil
    }
    // figOS keeps no loader or native apps: its list comes from its console (figosList), not INFO
    if try await isFigos(s) { return LoaderState(stub: stub, loader: nil, apps: [:], figos: true) }
    let caps = try await readCapabilities(s, stub: stub)
    let (apps, reads) = try await readApps(s, capabilities: caps, known: known)
    var own = caps.features.contains(.ownLoader)
    if !own {
        own = try await s.call(Cmd.info, Data([volumeSlot]), timeout: .seconds(4)).elementsEqual([Status.ok.rawValue, volumeMounted])
    }
    var state = LoaderState(stub: stub, loader: try await read(loaderSlot), apps: apps, capabilities: caps, ownLoader: own)
    state.infoReads = reads + 1
    return state
}

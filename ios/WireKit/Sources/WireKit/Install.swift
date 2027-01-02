import Foundation

// Installing an app package from the phone over K (src/wp2apps/install.py): INFO, BEGIN, DATA…, END.

public let loaderSlot = 0xFF

/// The first Watch 3 Pro stub that takes app slots 24…127 (cmf-watch-sdk docs/abi-1.4.md, "128 app slots").
public let slots128Stub: UInt32 = 71

/// App slots on the watch, 0…n−1: 8 before stub 8, 16 from it, 24 from stub 29 on a Watch Pro 2 and stub 26 on a
/// Watch 3 Pro, 128 from stub 71 on a Watch 3 Pro (cmf-watch-sdk src/wp2apps/install.py `slots`).
public func appSlots(stub: UInt32, model: UInt8) -> Int {
    if model == modelWp3 && stub >= slots128Stub { return 128 }
    return stub >= (model == modelWp3 ? 26 : 29) ? 24 : stub >= 8 ? 16 : 8
}

/// The stub's release from INFO on 0xFE; 1 when the reply doesn't say.
public func stubVersion(_ s: Requester) async throws -> UInt32 {
    try await stubInfo(s).version
}

func stubInfo(_ s: Requester) async throws -> Stub {
    parseStubReply(try await s.call(Cmd.info, Data([stubSlot]))) ?? Stub(version: 1, abiMinor: nil)
}

/// Package header byte 0x38: the model a loader is built for (0 Watch Pro 2, 2 Watch 3 Pro); 0 for every app.
let loaderModelOffset = 0x38
func loaderModel(_ stub: UInt8) -> UInt8 { stub == modelWp3 ? 2 : 0 }
let headerSize = 64, dataMax = 128

/// What install needs from a session: one request, the plain reply. KSession in the app, a fake in the tests.
public protocol Requester: Sendable {
    func call(_ c2: UInt16, _ payload: Data, timeout: Duration) async throws -> Data
}

extension Requester {
    func call(_ c2: UInt16, _ payload: Data) async throws -> Data { try await call(c2, payload, timeout: .seconds(6)) }
}

extension KSession: Requester {}

public struct PackageHeader: Equatable, Sendable {
    public var kind: Int
    public var name: String
    public var version: UInt32
    /// CRC-32 of the image: tells two builds with the same version apart.
    public var crc: UInt32
    /// Image bytes (header offset 36): the app order changes the CRC but never the size, so two loaders of
    /// different sizes are different builds.
    public var size: UInt32

    public init(kind: Int, name: String, version: UInt32, crc: UInt32 = 0, size: UInt32 = 0) {
        (self.kind, self.name, self.version, self.crc, self.size) = (kind, name, version, crc, size)
    }
}

public enum InstallError: LocalizedError, Equatable {
    case busy, notAPackage
    /// Every one of the watch's `slots` app slots holds another app.
    case noFreeSlot(slots: Int)
    case refused(UInt8)
    /// A loader built for the other watch model (header byte 0x38).
    case wrongModel
    /// A figOS app (kind 3) for a watch that doesn't run figOS.
    case needsFigos
    /// A native app or loader (kind 0, 1) for a watch that runs figOS: it takes figOS apps only.
    case figosOnly

    public var errorDescription: String? {
        switch self {
        case .busy: String(localized: "The watch is busy with an app. Go back to the watch face, then try again.")
        case .notAPackage: String(localized: "That file isn't a watch app.")
        case .noFreeSlot(let slots): String(localized: "All \(slots) app slots on the watch are taken. Delete an app you don't use, then try again.")
        case .refused(let code): refusedMessage(code)
        case .wrongModel: String(localized: "This is made for another watch model and can't run on this one.")
        case .needsFigos: String(localized: "This app needs the figOS firmware on the watch.")
        case .figosOnly: String(localized: "This watch runs figOS, which takes figOS apps only.")
        }
    }
}

/// What a stub status (`Status`) other than OK means to the owner.
func refusedMessage(_ code: UInt8) -> String {
    switch Status(rawValue: code) {
    case .busy?: String(localized: "The watch is busy with an app. Go back to the watch face, then try again.")
    case .io?: String(localized: "The watch couldn't write to its storage. Restart the watch, then try again.")
    case .crc?, .sequence?: String(localized: "The data arrived damaged. Keep the watch next to the phone, then try again.")
    case .full?: String(localized: "The watch's storage is full. Delete an app you don't use, then try again.")
    case .noApp?: String(localized: "The app isn't open on the watch.")
    case .paused?: String(localized: "The app on the watch is paused. Open it again, then try again.")
    default: String(localized: "The watch refused it (code \(code)). Try again; if it keeps happening, restart the watch.")
    }
}

/// The first stub that takes a package's widget icon trailer ("WP2W", cmf-watch-sdk docs/app-icons.md).
let trailerStub: UInt32 = 10

/// The package without its widget icon trailer, the same bytes as one packed without icons: body_crc doesn't cover
/// the trailer (package.strip_trailer). An older stub refuses any byte past what the header says.
func stripTrailer(_ p: Data) -> Data {
    guard p.count >= headerSize else { return p }
    let end = UInt64(headerSize) + UInt64(p.le(UInt32.self, at: 36)) + 4 * UInt64(p.le(UInt32.self, at: 44))
    return end < UInt64(p.count) ? Data(p.prefix(Int(end))) : p
}

/// The package header (`package.HEADER`: magic "WP2A", abi, kind, abi_minor, name[24], version, size, entry,
/// relocations, crc, …).
public func parseHeader(_ d: Data) -> PackageHeader? {
    guard d.count >= headerSize, d.prefix(4) == Data("WP2A".utf8) else { return nil }
    let name = d[d.startIndex + 8..<d.startIndex + 32].prefix { $0 != 0 }
    return PackageHeader(kind: Int(d[d.startIndex + 6]), name: String(decoding: name, as: UTF8.self),
                         version: d.le(UInt32.self, at: 32), crc: d.le(UInt32.self, at: 48),
                         size: d.le(UInt32.self, at: 36))
}

/// The store `device`s an app package runs on (cmf-watch-sdk docs/abi-1.4.md, "Watch models"): byte 5 of its
/// "WP2F" record, after the 96×96 icon or at the image's start; bit 0 Watch Pro 2, bit 1 Watch 3 Pro, 0 or no record
/// = every watch.
public func packageDevices(_ d: Data) -> [String] {
    let b = [UInt8](d)
    let image = headerSize
    let at = image + (b.count >= image + 4 && b[image..<image + 4].elementsEqual("WP2I".utf8) ? 16 + 96 * 96 * 3 : 0)
    let bits = b.count >= at + 6 && b[at..<at + 4].elementsEqual("WP2F".utf8) ? b[at + 5] : 0
    return [(UInt8(1), "watch_pro_2"), (2, "watch_3_pro")].filter { bits == 0 || bits & $0.0 != 0 }.map(\.1)
}

func check(_ r: Data) throws -> Data {
    guard let s = r.first else { throw InstallError.refused(0xFF) }
    if s == Status.busy.rawValue { throw InstallError.busy }
    guard s == Status.ok.rawValue else { throw InstallError.refused(s) }
    return Data(r.dropFirst())
}

/// Headers of the occupied slots (0…slots−1 and the loader).
public func installed(_ s: Requester, slots: Int) async throws -> [Int: PackageHeader] {
    var out: [Int: PackageHeader] = [:]
    for slot in Array(0..<slots) + [loaderSlot] {
        if let h = parseHeader(try check(try await s.call(Cmd.info, Data([UInt8(slot)])))) { out[slot] = h }
    }
    return out
}

/// Installs an app package into the slot of the same name, else the first free one, a loader package
/// (kind 1) into slot L, and a figOS app (kind 3) into 0xFB (`figosInstall` waits for figOS's outcome); returns the slot. `busy` while that app (or the loader's menu) runs on the watch.
/// An app's widget icon trailer goes to stub 10 as it is (the stub checks it and drops a broken one); an older stub
/// gets the package without it.
public func install(_ s: Requester, package: Data, progress: @Sendable (Double) -> Void) async throws -> Int {
    guard let pkg = parseHeader(package), [0, 1, kindWasm].contains(pkg.kind) else { throw InstallError.notAPackage }
    let slot: Int
    var file = package
    // figOS takes its own apps only, and only figOS takes them (said here, not left to the stub's INVALID)
    guard try await isFigos(s) == (pkg.kind == kindWasm) else {
        throw pkg.kind == kindWasm ? InstallError.needsFigos : InstallError.figosOnly
    }
    let info = try await stubInfo(s)
    if pkg.kind == kindWasm {
        slot = figosInstallSlot
    } else if pkg.kind == 1 {
        guard package[package.startIndex + loaderModelOffset] == loaderModel(info.model) else { throw InstallError.wrongModel }
        slot = loaderSlot
    } else {
        let stub = info.version
        if stub < trailerStub { file = stripTrailer(package) }
        let slots = appSlots(stub: stub, model: info.model)
        let used = try await installed(s, slots: slots)
        guard let free = used.first(where: { $0.key < slots && $0.value.name == pkg.name })?.key
            ?? (0..<slots).first(where: { used[$0] == nil }) else { throw InstallError.noFreeSlot(slots: slots) }
        slot = free
    }
    try await send(s, file, slot: slot, model: info.model, progress: progress)
    return slot
}

/// BEGIN, DATA… and END of one file into `slot`: an app package, or another file the stub keeps in a slot of its own.
func send(_ s: Requester, _ file: Data, slot: Int, model: UInt8, progress: @Sendable (Double) -> Void) async throws {
    var begin = Data([UInt8(slot)])
    begin.le(UInt32(file.count))
    begin.le(crc32(file))
    _ = try check(try await s.call(Cmd.begin, begin))
    for off in stride(from: 0, to: file.count, by: dataMax) {
        var d = Data()
        d.le(UInt32(off))
        let end = min(off + dataMax, file.count)
        d += file[file.startIndex + off..<file.startIndex + end]
        let r = try check(try await s.call(model == modelWp3 ? Cmd.dataWp3 : Cmd.data, d))
        guard r.count == 4, r.le(UInt32.self, at: 0) == UInt32(end) else { throw InstallError.refused(0xFE) }
        progress(Double(end) / Double(file.count))
    }
    _ = try check(try await s.call(Cmd.end, Data([0])))
}

/// Removes the app in `slot` with its data (stub DELETE). `busy` while that app runs on the watch.
public func remove(_ s: Requester, slot: Int) async throws {
    _ = try check(try await s.call(Cmd.delete, Data([UInt8(slot)])))
}

// MARK: Apps menu order (cmf-watch-sdk docs/app-order.md)

public enum OrderError: Error, Equatable {
    /// No single WP2ORDER table in the image, or one cut short: a loader older than the app order.
    case noTable
    /// More names than the table has fields (`orderCapacity`), or a name not 1…23 UTF-8 bytes.
    case badNames
}

/// Where the magic of each WP2ORDER table in the package starts; one in a loader that takes an order.
private func orderTables(_ p: [UInt8]) -> [Int] {
    let magic = [UInt8]("WP2ORDER".utf8)
    guard p.count >= headerSize + magic.count else { return [] }
    return (headerSize...p.count - magic.count).filter { i in p[i] == magic[0] && p[i..<i + magic.count].elementsEqual(magic) }
}

/// Fields of the table at `t`: 128 or 24 when `ORDEREND` follows that many, else 16 (cmf-watch-sdk docs/app-order.md).
private func orderFields(_ p: [UInt8], at t: Int) -> Int {
    let end = [UInt8]("ORDEREND".utf8)
    func endsAfter(_ n: Int) -> Bool {
        let e = t + n * 24
        return e + end.count <= p.count && p[e..<e + end.count].elementsEqual(end)
    }
    return endsAfter(128) ? 128 : endsAfter(24) ? 24 : 16
}

/// How many names the loader package's order table takes: 128 in a Watch 3 Pro loader for 128 app slots, 24 in a
/// loader for 24, else 16.
public func orderCapacity(_ package: Data) -> Int {
    let p = [UInt8](package)
    return orderTables(p).first.map { orderFields(p, at: $0 + 8) } ?? 16
}

/// The whole order after a drag in a list that shows only some of it (a search): the shown names move among the
/// places they hold, every other name keeps its place. `from` and `to` are the list's own offsets (`onMove`).
public func reorder(_ all: [String], shown: [String], from: IndexSet, to: Int) -> [String] {
    // as SwiftUI's move(fromOffsets:toOffset:), which WireKit doesn't link
    var moved = shown.enumerated().filter { !from.contains($0.offset) }.map(\.element)
    moved.insert(contentsOf: from.map { shown[$0] }, at: to - from.count(in: 0..<to))
    let shownSet = Set(shown)
    // names shown but not in the order yet go after it, in the order shown
    var order = all + shown.filter { !all.contains($0) }
    var next = moved.makeIterator()
    for i in order.indices where shownSet.contains(order[i]) {
        order[i] = next.next()!
    }
    return order
}

/// The loader package with the Apps menu order `names` (package names, first row first) in its WP2ORDER table,
/// re-signed: the image CRC at 0x30, then the header CRC at 0x34. Install it to slot 0xFF like any loader.
public func setOrder(_ package: Data, names: [String]) throws -> Data {
    var p = [UInt8](package)
    let hits = orderTables(p), field = 24
    guard hits.count == 1 else { throw OrderError.noTable }
    let t = hits[0] + 8, fields = orderFields(p, at: t)
    guard t + fields * field <= p.count else { throw OrderError.noTable }
    let encoded = names.map { [UInt8]($0.utf8) }
    guard encoded.count <= fields, encoded.allSatisfy({ (1...23).contains($0.count) }) else { throw OrderError.badNames }
    let table = encoded.flatMap { $0 + [UInt8](repeating: 0, count: field - $0.count) }
    p.replaceSubrange(t..<t + fields * field, with: table + [UInt8](repeating: 0, count: fields * field - table.count))
    func put(_ v: UInt32, at o: Int) { for k in 0..<4 { p[o + k] = UInt8(v >> (8 * k) & 0xFF) } }
    put(crc32(Data(p[headerSize...])), at: 0x30)
    put(crc32(Data(p[..<0x34])), at: 0x34)
    return Data(p)
}

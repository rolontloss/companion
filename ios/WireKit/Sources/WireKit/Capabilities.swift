import Foundation

// What the watch can do, as it says it (cmf-watch-sdk stub 73, wp2-core caps.rs, docs/capabilities.md), or as the
// stub number implies on an older stub. Everything the app draws from slot counts, page room and stub features reads
// this one value, so a watch that grows (24 to 128 apps) shows up on the phone without a phone update.

extension Cmd {
    /// What the stub can do, one reply (stub 73).
    static let caps: UInt16 = 0x90AC
    /// The used app slots with their package CRC, `listMax` a reply (stub 73).
    static let list: UInt16 = 0x90AD
}

/// The first stub that answers CAPS and LIST, on both watches.
public let capabilitiesStub: UInt32 = 73
/// The `code` widget record (cmf-watch-sdk stub 72).
public let codeWidgetStub: UInt32 = 72
/// Continuous heart tracking on a Watch Pro 2 (cmf-watch-sdk stub 62).
let healthStub: UInt32 = 62
/// The CAPS reply layout this app reads.
let capabilitiesLayout: UInt8 = 1

public struct Capabilities: Equatable, Sendable, Codable {
    public struct Features: OptionSet, Equatable, Sendable, Codable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        /// Widget records and start blobs (PUSH, stub 8).
        public static let push = Features(rawValue: 1 << 0)
        /// Widget records with columns (stub 10).
        public static let pushColumns = Features(rawValue: 1 << 1)
        /// The firmware brings its own App Loader and puts it back at boot (stub 58).
        public static let ownLoader = Features(rawValue: 1 << 2)
        /// INFO with each app's declarations record (stub 69, Watch 3 Pro).
        public static let appFeatures = Features(rawValue: 1 << 3)
        /// Several app pages next to the face (stub 69, Watch 3 Pro).
        public static let pages = Features(rawValue: 1 << 4)
        /// The page list apart from the card list (PAGES, stub 70, Watch 3 Pro).
        public static let pageList = Features(rawValue: 1 << 5)
        /// The notification icon pack and the seen list (stub 67, Watch 3 Pro).
        public static let notificationIcons = Features(rawValue: 1 << 6)
        /// The `code` widget record (stub 72).
        public static let codeWidget = Features(rawValue: 1 << 7)
        /// The Watch 3 Pro's widget types 4...7 on a Watch Pro 2 face (stub 12).
        public static let pro2Faces = Features(rawValue: 1 << 8)
        /// LIST: the installed apps in a few replies (stub 73).
        public static let appList = Features(rawValue: 1 << 9)
        /// Continuous heart tracking and the day's goals (stub 62, Watch Pro 2).
        public static let health = Features(rawValue: 1 << 10)
    }

    /// App slots 0...appSlots-1.
    public var appSlots: Int
    /// Pages the watch keeps next to the face; 0 where it keeps none.
    public var pageSlots: Int
    /// Names the Apps menu order table takes in the loader this stub brings.
    public var orderFields: Int
    public var features: Features
    /// The first 16 hex digits of the SDK commit the firmware was built from; nil when the build didn't know it, or the
    /// stub is older than `capabilitiesStub`.
    public var build: String?
    /// true: the watch said so (CAPS); false: derived from the stub number by the rules below.
    public var reported: Bool

    public init(appSlots: Int, pageSlots: Int, orderFields: Int, features: Features, build: String? = nil, reported: Bool) {
        (self.appSlots, self.pageSlots, self.orderFields) = (appSlots, pageSlots, orderFields)
        (self.features, self.build, self.reported) = (features, build, reported)
    }

    /// What a stub older than `capabilitiesStub` can do, by its number and model: the rules the app used before the
    /// watch could say it. Kept in this one place.
    public static func derived(stub: UInt32, model: UInt8) -> Capabilities {
        let wp3 = model == modelWp3
        // 8 before stub 8, 16 from it, 24 from stub 29 on a Watch Pro 2 and stub 26 on a Watch 3 Pro, 128 from stub 71
        // on a Watch 3 Pro (cmf-watch-sdk src/wp2apps/install.py `slots`)
        let slots: Int = wp3 && stub >= 71 ? 128 : stub >= (wp3 ? 26 : 29) ? 24 : stub >= 8 ? 16 : 8
        var f: Features = []
        if canPush(stub: stub) { f.insert(.push) }
        if canPushColumns(stub: stub) { f.insert(.pushColumns) }
        if stub >= UInt32(ownLoaderStub) { f.insert(.ownLoader) }
        if wp3 && stub >= notificationIconsStub { f.insert(.notificationIcons) }
        if wp3 && stub >= pagesStub { f.formUnion([.appFeatures, .pages]) }
        if wp3 && stub >= pageListStub { f.insert(.pageList) }
        if stub >= codeWidgetStub { f.insert(.codeWidget) }
        if !wp3 && stub >= pro2FacesStub { f.insert(.pro2Faces) }
        if !wp3 && stub >= healthStub { f.insert(.health) }
        // stub 69 shares the 8 card places with the pages; from 70 the page list holds up to maxPages
        let pages = wp3 && stub >= pageListStub ? maxPages : wp3 && stub >= pagesStub ? 8 : 0
        return Capabilities(appSlots: slots, pageSlots: pages, orderFields: slots >= 24 ? slots : 16, features: f, reported: false)
    }

    /// The CAPS reply: `status, layout, model, app slots, page slots, order fields, features u32le, stub u32le,
    /// build[8], reserved[4]`. nil when it isn't one this app reads.
    public static func parse(_ r: Data) -> Capabilities? {
        guard r.count >= 22, r[r.startIndex] == Status.ok.rawValue, r[r.startIndex + 1] == capabilitiesLayout else { return nil }
        let build = r[r.startIndex + 14..<r.startIndex + 22]
        let hex = build.map { String(format: "%02x", $0) }.joined()
        return Capabilities(appSlots: Int(r[r.startIndex + 3]), pageSlots: Int(r[r.startIndex + 4]),
                            orderFields: Int(r[r.startIndex + 5]), features: Features(rawValue: r.le(UInt32.self, at: 6)),
                            build: build.allSatisfy { $0 == 0 } ? nil : hex, reported: true)
    }
}

/// CAPS when the stub has it, else the stub number's rules.
public func readCapabilities(_ s: Requester, stub: Stub) async throws -> Capabilities {
    let derived = Capabilities.derived(stub: stub.version, model: stub.model)
    guard stub.version >= capabilitiesStub else { return derived }
    let r = try await s.call(Cmd.caps, Data([capabilitiesLayout]), timeout: .seconds(4))
    guard let caps = Capabilities.parse(r) else {
        // a newer layout than this app reads: the stub says BadRequest, and the rules still hold
        if r.first == Status.badRequest.rawValue { return derived }
        throw WireError.refused(r.first ?? 0xFF)
    }
    return caps
}

/// One LIST reply: `status, app slots, next start (app slots when done), n, n x (slot, crc u32le)`.
public struct AppListPage: Equatable, Sendable {
    public var slots: Int
    public var next: Int
    public var crcs: [Int: UInt32]

    public static func parse(_ r: Data) -> AppListPage? {
        guard r.count >= 4, r[r.startIndex] == Status.ok.rawValue else { return nil }
        let n = Int(r[r.startIndex + 3])
        guard r.count == 4 + 5 * n else { return nil }
        var crcs: [Int: UInt32] = [:]
        for i in 0..<n {
            let at = 4 + 5 * i
            crcs[Int(r[r.startIndex + at])] = r.le(UInt32.self, at: at + 1)
        }
        return AppListPage(slots: Int(r[r.startIndex + 1]), next: Int(r[r.startIndex + 2]), crcs: crcs)
    }
}

/// slot -> package CRC of every used app slot, in a few requests (stub 73, `Capabilities.Features.appList`).
public func readAppList(_ s: Requester) async throws -> [Int: UInt32] {
    var out: [Int: UInt32] = [:]
    var start = 0
    while true {
        let r = try await s.call(Cmd.list, Data([UInt8(start)]), timeout: .seconds(4))
        guard let page = AppListPage.parse(r) else { throw WireError.refused(r.first ?? 0xFF) }
        out.merge(page.crcs) { $1 }
        // done, or a stub that doesn't move on: stop rather than ask the same page again
        if page.next >= page.slots || page.next <= start { return out }
        start = page.next
    }
}

/// Headers of the occupied app slots. With LIST, INFO only for a slot whose CRC isn't in `known` (the headers the phone
/// kept from the last read); without it, INFO for every slot. `read` counts the INFO requests sent.
public func readApps(_ s: Requester, capabilities: Capabilities, known: [Int: PackageHeader] = [:])
    async throws -> (apps: [Int: PackageHeader], read: Int) {
    func info(_ slot: Int) async throws -> PackageHeader? {
        let r = try await s.call(Cmd.info, Data([UInt8(slot)]), timeout: .seconds(4))
        return r.first == Status.ok.rawValue ? parseHeader(Data(r.dropFirst())) : nil
    }
    var apps: [Int: PackageHeader] = [:]
    var read = 0
    if capabilities.features.contains(.appList) {
        for (slot, crc) in try await readAppList(s).sorted(by: { $0.key < $1.key }) where slot < capabilities.appSlots {
            if let h = known[slot], h.crc == crc {
                apps[slot] = h
            } else {
                read += 1
                apps[slot] = try await info(slot)
            }
        }
        return (apps, read)
    }
    for slot in 0..<capabilities.appSlots {
        read += 1
        apps[slot] = try await info(slot)
    }
    return (apps, read)
}

import Foundation

// Home (HomeKit) for watch apps (docs/miniapp-rpc.md, "0xA0–0xA4 Home"): the records and args, without HomeKit.
// The app's HomeService gives the rooms, controls and scenes and does the writes; the dispatcher (RPC.swift) checks
// the caps, the confirm for secure controls, and hides names unless "Show text on the watch" is on.

public enum HomeKind: UInt8, Sendable, CaseIterable {
    case light = 1, `switch`, outlet, fan, thermostat, lock, garage, door, window, blind
    case temperature, humidity, contact, motion, leak, smoke

    /// Writes to it open something or let someone in: the watch confirms first, and the cap is `home.secure`.
    public var secure: Bool { [.lock, .garage, .door, .window].contains(self) }
    /// Counted in a room's `on`.
    public var power: Bool { [.light, .switch, .outlet, .fan].contains(self) }
}

/// What every answer starts with: is the companion on screen (values fresh, writes at once), and °F.
public struct HomeState: Equatable, Sendable {
    public var live: Bool, fahrenheit: Bool
    public init(live: Bool, fahrenheit: Bool) { (self.live, self.fahrenheit) = (live, fahrenheit) }
}

public struct HomeRoom: Equatable, Sendable {
    public var id: UInt16, count: Int, on: Int, name: String
    public init(id: UInt16, count: Int, on: Int, name: String) { (self.id, self.count, self.on, self.name) = (id, count, on, name) }
}

/// One service of an accessory, as the watch shows it. `level`, `now`, `min`, `max`, `step` in the kind's unit
/// (°C × 10 for a thermostat, % otherwise).
public struct HomeControl: Equatable, Sendable {
    public var id: UInt16, kind: HomeKind, name: String
    public var on = false, reachable = true, known = true, switchable = false, attention = false
    /// nil: no level
    public var level: Int?
    public var now = 0, min = 0, max = 0, step = 0, state = 0

    public init(id: UInt16, kind: HomeKind, name: String) { (self.id, self.kind, self.name) = (id, kind, name) }
    public var secure: Bool { kind.secure }
}

public struct HomeScene: Equatable, Sendable {
    public var id: UInt16, secure: Bool, name: String
    public init(id: UInt16, secure: Bool, name: String) { (self.id, self.secure, self.name) = (id, secure, name) }
}

/// `home.set`: switch it (on, secured, open) or set its level.
public enum HomeWrite: Equatable, Sendable {
    case power(Bool)
    case level(Int)
}

/// `flags:u8 ‖ count:u8`; flags bit 0 live, bit 1 °F, bit 2 names hidden.
public func homeHead(_ s: HomeState, hidden: Bool, count: Int) -> Data {
    Data([(s.live ? 1 : 0) | (s.fahrenheit ? 2 : 0) | (hidden ? 4 : 0), UInt8(clamping: count)])
}

/// `room:u16 ‖ count:u8 ‖ on:u8 ‖ name` (≤ 24 bytes, empty when hidden).
public func homeRoomRecord(_ r: HomeRoom, show: Bool) -> Data {
    var d = Data()
    d.le(r.id)
    d += [UInt8(clamping: r.count), UInt8(clamping: r.on)]
    return show ? d + utf8Cut(r.name, 24) : d
}

/// `id:u16 ‖ type ‖ flags ‖ level:i16 ‖ now:i16 ‖ min:i16 ‖ max:i16 ‖ step ‖ state ‖ name` (≤ 32 bytes, empty when hidden).
public func homeControlRecord(_ c: HomeControl, show: Bool) -> Data {
    var d = Data()
    d.le(c.id)
    let flags = (c.on ? 1 : 0) | (c.reachable ? 0 : 2) | (c.secure ? 4 : 0) | (c.level != nil ? 8 : 0)
        | (c.known ? 0 : 16) | (c.switchable ? 32 : 0) | (c.attention ? 64 : 0)
    d += [c.kind.rawValue, UInt8(flags)]
    let leveled = c.level != nil
    d.le(Int16(clamping: c.level ?? 0))
    d.le(Int16(clamping: c.now))
    d.le(Int16(clamping: leveled ? c.min : 0))
    d.le(Int16(clamping: leveled ? c.max : 0))
    d += [UInt8(clamping: leveled ? c.step : 0), UInt8(clamping: c.state)]
    return show ? d + utf8Cut(c.name, 32) : d
}

/// `id:u16 ‖ flags ‖ name` (≤ 32 bytes, empty when hidden); flags bit 2 secure.
public func homeSceneRecord(_ s: HomeScene, show: Bool) -> Data {
    var d = Data()
    d.le(s.id)
    d.append(s.secure ? 4 : 0)
    return show ? d + utf8Cut(s.name, 32) : d
}

/// `home.set` args `id:u16 ‖ what:u8 ‖ value:i16 ‖ confirm:u8`; nil for anything else.
public func parseHomeSet(_ a: Data) -> (id: UInt16, write: HomeWrite, confirm: Bool)? {
    let b = [UInt8](a)
    guard b.count == 6, b[2] <= 1, b[5] <= 1 else { return nil }
    let value = Int(a.le(Int16.self, at: 3))
    let write: HomeWrite
    if b[2] == 0 {
        guard value == 0 || value == 1 else { return nil }
        write = .power(value == 1)
    } else {
        write = .level(value)
    }
    return (a.le(UInt16.self, at: 0), write, b[5] == 1)
}

/// `home.scene` args `id:u16 ‖ confirm:u8`; nil for anything else.
public func parseHomeScene(_ a: Data) -> (id: UInt16, confirm: Bool)? {
    let b = [UInt8](a)
    guard b.count == 3, b[2] <= 1 else { return nil }
    return (a.le(UInt16.self, at: 0), b[2] == 1)
}

/// The most records after the head: an answer has at most 32.
public let homeMax = 31

/// The head and the records of one answer.
func homeAnswer(_ s: HomeState, hidden: Bool, _ records: [Data]) -> [Data] {
    let r = Array(records.prefix(homeMax))
    return [homeHead(s, hidden: hidden, count: r.count)] + r
}

/// Ids for HomeKit's UUIDs, small enough for the watch: kept as given, never reused.
public struct HomeIDs: Codable, Equatable, Sendable {
    public private(set) var ids: [String: UInt16] = [:]
    public private(set) var next: UInt16 = 1
    public init() {}

    /// The id of `key`, given now if it had none. 0xFFFF and up are never given (65,534 things).
    public mutating func id(_ key: String) -> UInt16 {
        if let id = ids[key] { return id }
        guard next <= 0xFFFE else { return 0xFFFF }
        let id = next
        ids[key] = id
        next += 1
        return id
    }

    /// The key an id was given for.
    public func key(_ id: UInt16) -> String? { ids.first { $0.value == id }?.key }
}

import Foundation

/// The Vela Nav watch app's protocol, phone side (fmctools/apps `apps/vela-nav/src/proto.rs` is the reference).
/// Every phone message is `n1` + kind + seq + body, little-endian; `seq` counts every phone message and wraps.
public enum Maneuver: UInt8, Sendable {
    case none = 0, straight, slightLeft, left, sharpLeft, slightRight, right, sharpRight, keepLeft, keepRight, uTurn,
         roundabout, offRoute, arrive
}

public struct VelaFlags: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let active = VelaFlags(rawValue: 1 << 0)
    public static let arrived = VelaFlags(rawValue: 1 << 1)
    public static let imperial = VelaFlags(rawValue: 1 << 3)
    public static let fix = VelaFlags(rawValue: 1 << 4)
    public static let clock24 = VelaFlags(rawValue: 1 << 5)
    public static let snapshot = VelaFlags(rawValue: 1 << 6)
}

/// One `S` message: the drive, about once a second.
public struct DriveState: Equatable, Sendable {
    public var flags: VelaFlags
    public var maneuver: Maneuver
    public var distM: Int
    public var after: Maneuver = .none
    public var afterM: Int = 0
    public var remainingM: Int
    public var remainingS: Int
    public var limit: Int = 0
    /// metres east / north of the drive's origin: never latitude and longitude
    public var x: Int
    public var y: Int
    /// degrees clockwise from north
    public var courseDeg: Double
    /// index of the first route point still ahead
    public var progress: Int

    public init(flags: VelaFlags, maneuver: Maneuver, distM: Int, after: Maneuver = .none, afterM: Int = 0,
                remainingM: Int, remainingS: Int, x: Int, y: Int, courseDeg: Double, progress: Int) {
        (self.flags, self.maneuver, self.distM, self.after, self.afterM) = (flags, maneuver, distM, after, afterM)
        (self.remainingM, self.remainingS, self.x, self.y, self.courseDeg, self.progress) =
            (remainingM, remainingS, x, y, courseDeg, progress)
    }

    public static func == (a: DriveState, b: DriveState) -> Bool {
        a.flags == b.flags && a.maneuver == b.maneuver && a.distM == b.distM && a.after == b.after
            && a.afterM == b.afterM && a.remainingM == b.remainingM && a.remainingS == b.remainingS && a.x == b.x
            && a.y == b.y && a.progress == b.progress && Int(a.courseDeg) == Int(b.courseDeg)
    }
}

/// Numbers past a field's range go as its largest value (65535 m to the next turn, 655,350 m and 65535 s left);
/// Vela Nav shows those with a "+".
public struct VelaEncoder: Sendable {
    public private(set) var seq: UInt8 = 0
    public init() {}

    static func u16(_ v: Int) -> [UInt8] { let c = UInt16(clamping: max(0, v)); return [UInt8(c & 0xFF), UInt8(c >> 8)] }
    static func i16(_ v: Int) -> [UInt8] { let c = UInt16(bitPattern: Int16(clamping: v)); return [UInt8(c & 0xFF), UInt8(c >> 8)] }
    static func i32(_ v: Int) -> [UInt8] {
        let c = UInt32(bitPattern: Int32(clamping: v))
        return [UInt8(c & 0xFF), UInt8((c >> 8) & 0xFF), UInt8((c >> 16) & 0xFF), UInt8(c >> 24)]
    }

    mutating func frame(_ kind: Character, _ body: [UInt8]) -> Data {
        var d = Data("n1".utf8)
        d.append(kind.asciiValue!)
        d.append(seq)
        d.append(contentsOf: body)
        seq &+= 1
        return d
    }

    public mutating func state(_ s: DriveState) -> Data {
        let course = Int((s.courseDeg.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
            / 360 * 65536) & 0xFFFF
        var b: [UInt8] = [s.flags.rawValue, s.maneuver.rawValue]
        b += Self.u16(s.distM) + [s.after.rawValue] + Self.u16(s.afterM)
        b += Self.u16((s.remainingM + 5) / 10) + Self.u16(s.remainingS) + [UInt8(clamping: s.limit)]
        b += Self.i32(s.x) + Self.i32(s.y) + Self.u16(course) + Self.u16(s.progress)
        return frame("S", b)
    }

    /// The road being entered: cut to 100 bytes on a character boundary.
    public mutating func text(_ t: String) -> Data {
        var out = [UInt8]()
        for ch in t { let u = Array(String(ch).utf8); if out.count + u.count > 100 { break }; out += u }
        return frame("T", out)
    }

    /// A route line in up to 30-point chunks (`B`, `R`…, `E`). Points in metres; `scale` metres per unit keeps
    /// them in i16 (the watch takes up to 512 points: thin first).
    public mutating func route(id: UInt8, points: [(x: Int, y: Int)], frameTag: Int) -> [Data] {
        let far = points.map { max(abs($0.x), abs($0.y)) }.max() ?? 0
        let scale = max(1, min(255, far / 32000 + 1))
        var out = [frame("B", [id] + Self.u16(points.count) + [UInt8(scale)] + Self.u16(frameTag))]
        var i = 0
        while i < points.count {
            let n = min(30, points.count - i)
            var b: [UInt8] = [id] + Self.u16(i) + [UInt8(n)]
            for p in points[i..<(i + n)] { b += Self.i16(p.x / scale) + Self.i16(p.y / scale) }
            out.append(frame("R", b))
            i += n
        }
        out.append(frame("E", [id] + Self.u16(points.count)))
        return out
    }

    /// Which shortcuts the watch may offer (Home, Work: only whether each is set) and how a start went.
    public mutating func places(home: Bool, work: Bool, status: StartStatus = .idle) -> Data {
        frame("P", [(home ? 1 : 0) | (work ? 2 : 0), status.rawValue])
    }
}

/// How the last drive started from the watch went (`P`'s status byte).
public enum StartStatus: UInt8, Sendable {
    case idle = 0, starting, failed
    /// The phone needs a tap first: FMC Companion was in the background and posted a notification to start it.
    case onPhone
}

/// What Navigation still owes the watch. Only the newest of each kind is kept, so a pause (a call on the watch, a
/// slow link) never leaves a queue of old turns to replay: the sender takes whatever is owed when the link is free.
public struct VelaOwed: Equatable, Sendable {
    public enum Batch: Equatable, Sendable {
        /// everything: the shortcuts, the line, the road and the state
        case snapshot
        /// the shortcuts and/or the newest state
        case update(places: Bool, state: Bool)
    }

    public private(set) var snapshot = false
    public private(set) var places = false
    public private(set) var state = false

    public init() {}

    public mutating func owe(snapshot s: Bool = false, places p: Bool = false, state st: Bool = false) {
        snapshot = snapshot || s
        places = places || p
        state = state || st
    }

    /// The next batch to build and send, and nothing more is owed after it; nil when nothing is.
    public mutating func take() -> Batch? {
        defer { self = VelaOwed() }
        if snapshot { return .snapshot }
        if places || state { return .update(places: places, state: state) }
        return nil
    }
}

/// What the watch sends: `n1Q` (send everything) or `n1A` + 1/2 (start a drive Home / Work).
public enum VelaAsk: Equatable, Sendable {
    case snapshot, start(home: Bool)
    public static func parse(_ d: Data) -> VelaAsk? {
        let b = [UInt8](d)
        guard b.count >= 3, b[0] == UInt8(ascii: "n"), b[1] == UInt8(ascii: "1") else { return nil }
        switch b[2] {
        case UInt8(ascii: "Q"): return .snapshot
        case UInt8(ascii: "A") where b.count >= 4 && (b[3] == 1 || b[3] == 2): return .start(home: b[3] == 1)
        default: return nil
        }
    }
}


/// A route ready to follow: its line in metres from an origin, and its turns by distance along it. Built from
/// MapKit's MKRoute (App/Services/Navigation.swift), or any router that gives a line and step lengths.
public struct NavRoute: Sendable {
    public struct Turn: Sendable {
        /// metres along the route where it is
        public var at: Double
        public var maneuver: Maneuver
        /// the road entered (the step's instruction text when the router gives no name)
        public var road: String
    }

    public let origin: (lat: Double, lon: Double)
    public let points: [(x: Double, y: Double)]
    public let cum: [Double]
    public let turns: [Turn]
    public let seconds: Double
    public var length: Double { cum.last ?? 0 }

    /// `coords`: the line. `steps`: each step's length and text, in order (MKNavRoute.Step.distance and
    /// .instructions); a step's maneuver is the one at its start, read from the line's bend there.
    public init(coords: [(lat: Double, lon: Double)], steps: [(distance: Double, text: String)], seconds: Double) {
        let o = coords.first ?? (0, 0)
        origin = o
        let pts = coords.map { NavGeo.local($0, origin: o) }
        points = pts
        var c = [0.0]
        for i in 1..<max(1, pts.count) { c.append(c[i - 1] + NavGeo.dist(pts[i - 1], pts[i])) }
        cum = c
        self.seconds = seconds
        // MapKit's first step is the start (distance 0); every later step starts with its maneuver
        var t: [Turn] = []
        var at = 0.0
        for (i, s) in steps.enumerated() {
            if i > 0 || !s.text.isEmpty {
                let m = NavRoute.maneuver(text: s.text) ?? NavRoute.bend(pts, c, at: at)
                // "The destination is on your right" is the last step's text: the arrival is at the line's end
                t.append(Turn(at: m == .arrive ? (c.last ?? at) : at, maneuver: m,
                              road: m == .arrive ? "Destination" : NavRoute.road(s.text)))
            }
            at += s.distance
        }
        // the end of the line is the arrival
        if t.last?.maneuver != .arrive { t.append(Turn(at: c.last ?? at, maneuver: .arrive, road: "Destination")) }
        turns = t
    }

    /// The point `s` metres along the line, as latitude and longitude (for replaying a route as fake fixes).
    public func coordinate(at s: Double) -> (lat: Double, lon: Double) {
        let p = NavGeo.point(points, cum, s), k = 180 / Double.pi
        return (origin.lat + p.y / NavGeo.r * k, origin.lon + p.x / (NavGeo.r * cos(origin.lat / k)) * k)
    }

    /// The road from an instruction ("Turn left onto Elm St" -> "Elm St"); the whole text when there is no "onto".
    static func road(_ text: String) -> String {
        for k in [" onto ", " on ", " toward ", " to "] {
            if let r = text.range(of: k, options: .caseInsensitive) { return String(text[r.upperBound...]) }
        }
        return text
    }

    /// The turn from MapKit's English words; nil for other languages or words it doesn't know (then the bend).
    static func maneuver(text: String) -> Maneuver? {
        let t = text.lowercased()
        func has(_ w: String...) -> Bool { w.contains { t.contains($0) } }
        if has("roundabout", "traffic circle", "rotary") { return .roundabout }
        if has("u-turn", "make a u") { return .uTurn }
        if has("destination", "arrive") { return .arrive }
        if has("sharp left") { return .sharpLeft }
        if has("sharp right") { return .sharpRight }
        if has("slight left", "bear left") { return .slightLeft }
        if has("slight right", "bear right") { return .slightRight }
        if has("keep left", "stay left", "exit left") { return .keepLeft }
        if has("keep right", "stay right", "exit right", "take exit", "take the exit") { return .keepRight }
        if has("turn left", "left onto", "left turn") { return .left }
        if has("turn right", "right onto", "right turn") { return .right }
        if has("continue", "straight", "head ") { return .straight }
        return nil
    }

    /// The turn from the line itself: the heading 25 m before `at` against 25 m after.
    static func bend(_ p: [(x: Double, y: Double)], _ cum: [Double], at: Double) -> Maneuver {
        let a = NavGeo.point(p, cum, at - 25), b = NavGeo.point(p, cum, at), c = NavGeo.point(p, cum, at + 25)
        let h1 = NavGeo.heading(a, b), h2 = NavGeo.heading(b, c)
        var d = h2 - h1
        while d > 180 { d -= 360 }
        while d < -180 { d += 360 }
        switch d {
        case ..<(-150): return .uTurn
        case ..<(-110): return .sharpLeft
        case ..<(-45): return .left
        case ..<(-15): return .slightLeft
        case ...15: return .straight
        case ...45: return .slightRight
        case ...110: return .right
        case ...150: return .sharpRight
        default: return .uTurn
        }
    }
}

enum NavGeo {
    static let r = 6_371_000.0
    static func local(_ c: (lat: Double, lon: Double), origin o: (lat: Double, lon: Double)) -> (x: Double, y: Double) {
        let k = Double.pi / 180
        return ((c.lon - o.lon) * k * r * cos(o.lat * k), (c.lat - o.lat) * k * r)
    }
    static func dist(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Double { hypot(b.x - a.x, b.y - a.y) }
    static func heading(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Double {
        (atan2(b.x - a.x, b.y - a.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }
    /// The point `s` metres along the line (clamped to its ends).
    static func point(_ p: [(x: Double, y: Double)], _ cum: [Double], _ s: Double) -> (x: Double, y: Double) {
        guard p.count > 1 else { return p.first ?? (0, 0) }
        let s = min(max(s, 0), cum.last!)
        var i = 1
        while i < p.count - 1 && cum[i] < s { i += 1 }
        let seg = cum[i] - cum[i - 1]
        let f = seg > 0 ? (s - cum[i - 1]) / seg : 0
        return (p[i - 1].x + (p[i].x - p[i - 1].x) * f, p[i - 1].y + (p[i].y - p[i - 1].y) * f)
    }
}

/// Follows the route from GPS fixes and gives the watch's state. Pure: feed it fixes.
public struct Follower: Sendable {
    public let route: NavRoute
    public var imperial = true
    /// metres off the line before it counts as off the route (three fixes in a row)
    public var offLimit = 45.0
    private var lastS = 0.0
    private var offCount = 0
    public private(set) var arrived = false
    /// The route points the watch gets (indices into `route.points`): every one up to `lineMax`, else every nth with
    /// both ends. `progress` counts in these, not in the full line.
    public let lineSource: [Int]
    /// The watch keeps at most 512 route points (vela-nav proto.rs ROUTE_MAX).
    public static let lineMax = 500

    public init(route: NavRoute) {
        self.route = route
        let n = route.points.count
        if n <= Follower.lineMax {
            lineSource = Array(0..<n)
        } else {
            let step = Double(n - 1) / Double(Follower.lineMax - 1)
            lineSource = (0..<Follower.lineMax).map { Int((Double($0) * step).rounded()) }
        }
    }

    /// The first point of the watch's line still ahead of `s` metres along the route.
    func progress(at s: Double) -> Int {
        let full = route.cum.firstIndex { $0 > s } ?? route.points.count - 1
        return lineSource.firstIndex { $0 >= full } ?? lineSource.count - 1
    }

    /// Where along the route a fix is: the nearest point within 300 m ahead of / 50 m behind the last one (a route
    /// that passes near itself doesn't jump), and how far off the line it is. Off the route, anywhere ahead: a
    /// detour may join it again further on (the app also asks MapKit for a new route then).
    func locate(_ p: (x: Double, y: Double)) -> (s: Double, off: Double) {
        let pts = route.points, cum = route.cum
        let ahead = offCount >= 3 ? .infinity : lastS + 300
        var best = (s: lastS, off: Double.infinity)
        for i in 1..<pts.count where cum[i] >= lastS - 50 && cum[i - 1] <= ahead {
            let a = pts[i - 1], b = pts[i]
            let (dx, dy) = (b.x - a.x, b.y - a.y)
            let len2 = dx * dx + dy * dy
            let f = len2 > 0 ? min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / len2, 0), 1) : 0
            let q = (a.x + dx * f, a.y + dy * f)
            let d = hypot(p.x - q.0, p.y - q.1)
            if d < best.off { best = (cum[i - 1] + f * (cum[i] - cum[i - 1]), d) }
        }
        return best
    }

    /// The watch's state for a fix (`courseDeg` < 0 when unknown).
    public mutating func update(lat: Double, lon: Double, courseDeg: Double) -> (state: DriveState, road: String) {
        let p = NavGeo.local((lat, lon), origin: route.origin)
        let at = locate(p)
        offCount = at.off > offLimit ? offCount + 1 : 0
        if at.off <= offLimit { lastS = max(lastS - 50, at.s) }
        var flags: VelaFlags = [.active, .fix]
        if imperial { flags.insert(.imperial) }
        let left = max(0, route.length - lastS)
        let secs = route.length > 0 ? Int(route.seconds * left / route.length) : 0
        let course = courseDeg >= 0 ? courseDeg : NavGeo.heading(NavGeo.point(route.points, route.cum, lastS - 5),
                                                             NavGeo.point(route.points, route.cum, lastS + 5))
        if left < 20 { arrived = true }
        if arrived {
            flags.insert(.arrived)
            return (DriveState(flags: flags, maneuver: .arrive, distM: 0, remainingM: 0, remainingS: 0, x: Int(p.x),
                               y: Int(p.y), courseDeg: course, progress: lineSource.count - 1), "Destination")
        }
        if offCount >= 3 {
            return (DriveState(flags: flags, maneuver: .offRoute, distM: 0, remainingM: Int(left), remainingS: secs,
                               x: Int(p.x), y: Int(p.y), courseDeg: course, progress: progress(at: lastS)), "")
        }
        let next = route.turns.firstIndex { $0.at > lastS + 1 } ?? route.turns.count - 1
        let t = route.turns[next]
        let after = next + 1 < route.turns.count ? route.turns[next + 1] : nil
        return (DriveState(flags: flags, maneuver: t.maneuver, distM: Int(t.at - lastS), after: after?.maneuver ?? .none,
                           afterM: after.map { Int($0.at - t.at) } ?? 0, remainingM: Int(left), remainingS: secs,
                           x: Int(p.x), y: Int(p.y), courseDeg: course, progress: progress(at: lastS)), t.road)
    }

    /// The route as the watch's line (`lineSource`).
    public func line() -> [(x: Int, y: Int)] {
        lineSource.map { (Int(route.points[$0].x), Int(route.points[$0].y)) }
    }
}

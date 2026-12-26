import Foundation
import Testing
@testable import WireKit

// A made-up square grid near 0°N 0°E (not a real place): 600 m north, left 500 m, right 400 m.
private let k = 1 / 111_195.0  // degrees per metre at the equator
private func c(_ x: Double, _ y: Double) -> (lat: Double, lon: Double) { (y * k, x * k) }
private let line = [c(0, 0), c(0, 300), c(0, 600), c(-250, 600), c(-500, 600), c(-500, 800), c(-500, 1000)]
private let steps: [(distance: Double, text: String)] = [(0, ""), (600, "Head north on Oak St"),
    (500, "Turn left onto Maple Ave"), (400, "Turn right onto Cedar St"), (0, "The destination is on your right")]

@Test func velaStateBytesMatchTheWatchParser() {
    var e = VelaEncoder()
    let s = DriveState(flags: [.active, .fix, .imperial], maneuver: .left, distM: 420, after: .right, afterM: 500,
                       remainingM: 1320, remainingS: 95, x: -3, y: 180, courseDeg: 90, progress: 2)
    let d = [UInt8](e.state(s))
    // n1 S seq | flags man dist(2) after afterM(2) remaining10m(2) remainingS(2) limit x(4) y(4) course(2) progress(2)
    #expect(d.count == 4 + 24)
    #expect(Array(d[0..<4]) == [0x6E, 0x31, 0x53, 0])
    #expect(d[4] == 0b11001 && d[5] == 3)
    #expect(d[6] == 0xA4 && d[7] == 0x01)  // 420
    #expect(d[8] == 6)
    #expect(d[11] == 132 && d[12] == 0)  // 1320 m in 10 m
    #expect(Array(d[16..<20]) == [0xFD, 0xFF, 0xFF, 0xFF])  // -3
    #expect(d[24] == 0x00 && d[25] == 0x40)  // 90° = 0x4000 of 65536
    #expect([UInt8](e.text("x"))[3] == 1)  // seq counts every message
}

@Test func velaRouteChunksAndTextCut() {
    var e = VelaEncoder()
    let pts = (0..<65).map { (x: $0 * 10, y: -$0 * 10) }
    let m = e.route(id: 7, points: pts, frameTag: 3)
    #expect(m.count == 1 + 3 + 1)
    #expect([UInt8](m[1])[2] == UInt8(ascii: "R") && [UInt8](m[1])[7] == 30)
    #expect([UInt8](m[3])[7] == 5)
    let long = String(repeating: "é", count: 80)  // 2 bytes each: cut at 100 bytes, never mid-character
    #expect(e.text(long).count == 4 + 100)
    #expect(VelaAsk.parse(Data("n1Q".utf8)) == .snapshot)
    #expect(VelaAsk.parse(Data([0x6E, 0x31, 0x41, 2])) == .start(home: false))
}

@Test func navTurnsFromGeometryAndWords() {
    let r = NavRoute(coords: line, steps: steps, seconds: 180)
    #expect(abs(r.length - 1500) < 2)
    #expect(r.turns.map(\.maneuver) == [.straight, .left, .right, .arrive])
    #expect(r.turns.map(\.at) == [0, 600, 1100, r.length])
    #expect(r.turns[1].road == "Maple Ave")
    // words in another language: the bend still says left
    let r2 = NavRoute(coords: line, steps: [(0, ""), (600, "Départ"), (500, "Tournez à gauche"), (400, "x")], seconds: 1)
    #expect(r2.turns[1].maneuver == .left && r2.turns[2].maneuver == .right)
}

@Test func navFollowCountsDownAndRerouteDetects() {
    var f = Follower(route: NavRoute(coords: line, steps: steps, seconds: 180))
    var got: [(Maneuver, Int)] = []
    for y in stride(from: 0.0, through: 560, by: 80) {
        let s = f.update(lat: c(3, y).lat, lon: c(3, y).lon, courseDeg: 0).state  // 3 m off the line
        got.append((s.maneuver, s.distM))
    }
    #expect(got.first! == (.left, 600))
    #expect(got.last! == (.left, 40))
    let after = f.update(lat: c(-100, 600).lat, lon: c(-100, 600).lon, courseDeg: 270)
    #expect(after.state.maneuver == .right && after.state.distM == 400 && after.road == "Cedar St")
    // three fixes 120 m off the line: off route
    var last = after.state
    for _ in 0..<3 { last = f.update(lat: c(-100, 720).lat, lon: c(-100, 720).lon, courseDeg: 0).state }
    #expect(last.maneuver == .offRoute)
    for y in [700.0, 850, 995] { last = f.update(lat: c(-500, y).lat, lon: c(-500, y).lon, courseDeg: 0).state }
    #expect(last.flags.contains(.arrived))
}

@Test func navProgressCountsInTheThinnedLine() {
    // 2001 points 5 m apart, due north: 10 km, more than the watch's line holds
    let pts = (0...2000).map { c(0, Double($0) * 5) }
    var f = Follower(route: NavRoute(coords: pts, steps: [(0, ""), (10_000, "Head north")], seconds: 600))
    let line = f.line()
    #expect(line.count == Follower.lineMax)
    #expect(line.first! == (0, 0) && abs(line.last!.y - 10_000) <= 1)
    // halfway along: the first line point ahead is about halfway through the thinned line, not index ~1000
    var s = f.update(lat: c(0, 0).lat, lon: c(0, 0).lon, courseDeg: 0).state
    for y in stride(from: 250.0, through: 5_000, by: 250) {
        s = f.update(lat: c(0, y).lat, lon: c(0, y).lon, courseDeg: 0).state
    }
    #expect(s.progress < line.count)
    #expect(abs(line[s.progress].y - 5_000) <= 25)
    #expect(line[s.progress].y > 5_000 - 1)
    #expect(line[max(0, s.progress - 1)].y <= 5_000)
}

@Test func navOwedKeepsOnlyTheNewest() {
    var o = VelaOwed()
    #expect(o.take() == nil)
    // a minute of states while the watch was paused: one state goes after it, not sixty
    for _ in 0..<60 { o.owe(state: true) }
    #expect(o.take() == .update(places: false, state: true))
    #expect(o.take() == nil)
    o.owe(places: true)
    o.owe(state: true)
    #expect(o.take() == .update(places: true, state: true))
    // a snapshot carries everything
    o.owe(state: true)
    o.owe(snapshot: true)
    o.owe(places: true)
    #expect(o.take() == .snapshot)
    #expect(o.take() == nil)
}

@Test func velaClampsAtTheFieldsLargestValue() {
    var e = VelaEncoder()
    let s = DriveState(flags: [.active], maneuver: .straight, distM: 70_000, remainingM: 900_000, remainingS: 80_000,
                       x: 0, y: 0, courseDeg: 0, progress: 0)
    let d = [UInt8](e.state(s))
    #expect(Array(d[6...7]) == [0xFF, 0xFF])
    #expect(Array(d[11...14]) == [0xFF, 0xFF, 0xFF, 0xFF])
    #expect([UInt8](e.places(home: true, work: false, status: .onPhone)).suffix(2) == [1, 3])
}

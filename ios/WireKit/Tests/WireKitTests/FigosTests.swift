import Foundation
import Testing
@testable import WireKit

/// A 64-byte WP2A header of `kind` named `name`, then `image`.
func wp2a(kind: Int, name: String, version: UInt32 = 0, image: Data = Data()) -> Data {
    var h = Data("WP2A".utf8) + Data([1, 0, UInt8(kind), 0])
    h += Data(name.utf8) + Data(count: 24 - name.utf8.count)
    h.le(version)
    h.le(UInt32(image.count))
    h += Data(count: headerSize - h.count)
    return h + image
}

/// The stub with figOS (or without: `figos` false answers 0xFC as stub 13 does) and figOS's console: `answers` maps
/// a console line to the "@" lines it gets; END on 0xFB queues `outcome`.
final class FakeFigos: Requester, Channel, @unchecked Sendable {
    var figos = true
    var calls: [(UInt16, Data)] = []
    var sent: [String] = []
    var events: [String] = []
    var answers: [String: [String]] = [:]
    var outcome = "@APP installed tally"
    var beginSlot: UInt8?

    func call(_ c2: UInt16, _ payload: Data, timeout: Duration) async throws -> Data {
        calls.append((c2, payload))
        switch c2 {
        case Cmd.info:
            if payload.first == stubSlot { return Data([0, 13, 0, 0, 0, 4]) }
            if payload.first == figosSlot { return figos ? Data([0]) + wp2a(kind: kindShell, name: "figOS") : Data([1]) }
            return Data([0])
        case Cmd.begin:
            beginSlot = payload.first
            return Data([0])
        case Cmd.data:
            var r = Data([0])
            r.le(UInt32(Int(payload.le(UInt32.self, at: 0)) + payload.count - 4))
            return r
        case Cmd.end:
            if beginSlot == UInt8(figosInstallSlot) { events.append(outcome) }
            return Data([0])
        default: return Data([0])
        }
    }

    func send(_ data: Data) async throws {
        let line = String(decoding: data, as: UTF8.self)
        sent.append(line)
        events += answers[line] ?? ["@ERR unknown command"]
    }

    func recv(timeout: Duration) async throws -> Data {
        guard !events.isEmpty else { throw WireError.timeout("no message") }
        return Data(events.removeFirst().utf8)
    }
}

@Test func tellsFigos() async throws {
    let f = FakeFigos()
    #expect(try await isFigos(f))
    f.figos = false
    #expect(try await !isFigos(f))
    #expect(try await !isFigos(FakeWatch()), "stock: 0xFC never answers")
}

@Test func readLoaderOnFigosReadsNoSlots() async throws {
    let f = FakeFigos()
    let s = try #require(try await readLoader(f))
    #expect(s.figos && s.apps.isEmpty && s.loader == nil)
    #expect(!f.calls.contains { $0.0 == Cmd.info && $0.1.first == 0 }, "no app slot is read on figOS")
    f.figos = false
    #expect(try await readLoader(f)?.figos == false)
}

@Test func figosAppGoesToFB() async throws {
    let f = FakeFigos()
    let id = try await figosInstall(f, package: wp2a(kind: kindWasm, name: "tally", version: 1 << 20, image: Data(count: 300))) { _ in }
    #expect(id == "tally")
    #expect(f.beginSlot == 0xFB)
    #expect(f.calls.filter { $0.0 == Cmd.data }.count == 3, "364 bytes in 128-byte DATA")
}

@Test func figosInstallRefusal() async throws {
    let f = FakeFigos()
    f.outcome = "@APP not installed: no room"
    await #expect(throws: FigosError.notInstalled("no room")) {
        try await figosInstall(f, package: wp2a(kind: kindWasm, name: "tally")) { _ in }
    }
}

@Test func kindsStayOnTheirWatch() async throws {
    let f = FakeFigos()
    await #expect(throws: InstallError.figosOnly) { try await install(f, package: wp2a(kind: 0, name: "app")) { _ in } }
    await #expect(throws: InstallError.figosOnly) { try await install(f, package: wp2a(kind: 1, name: "loader")) { _ in } }
    f.figos = false
    await #expect(throws: InstallError.needsFigos) { try await install(f, package: wp2a(kind: kindWasm, name: "tally")) { _ in } }
    #expect(!f.calls.contains { $0.0 == Cmd.begin }, "nothing sent")
    await #expect(throws: InstallError.notAPackage) { try await install(f, package: wp2a(kind: kindShell, name: "figOS")) { _ in } }
}

@Test func parsesListLines() {
    #expect(parseFigosApp(#"@APP tally "Tally" 1234 bytes v1049601"#)
        == FigosApp(id: "tally", name: "Tally", bytes: 1234, version: 1049601))
    #expect(parseFigosApp(#"@APP tally "Tally" 1234 bytes"#)?.version == 0, "an older figOS: v0")
    #expect(parseFigosApp(#"@APP my-app "My "big" app" 9 bytes v3, running, damaged"#)
        == FigosApp(id: "my-app", name: #"My "big" app"#, bytes: 9, version: 3, running: true, damaged: true))
    #expect(parseFigosApp(#"@APP crash "Crash" 77 bytes, damaged"#)?.damaged == true)
    #expect(parseFigosApp("@APP 2 installed") == nil)
    #expect(parseFigosApp("@OK app list") == nil)
    #expect(parseFigosApp("@APP installed tally") == nil)
}

@Test func listsApps() async throws {
    let f = FakeFigos()
    f.answers["app list"] = ["@OK app list", #"@APP tally "Tally" 1234 bytes v1"#, #"@APP crash "Crash" 9 bytes, damaged"#, "@APP 2 installed"]
    let apps = try await figosList(f)
    #expect(apps.map(\.id) == ["tally", "crash"])
    #expect(apps.map(\.version) == [1, 0])
    f.answers["app list"] = ["@OK app list", "@APP 0 installed"]
    #expect(try await figosList(f) == [])
}

@Test func removesApps() async throws {
    let f = FakeFigos()
    f.answers["app remove tally"] = ["@OK app remove tally", "@APP removed tally"]
    try await figosRemove(f, id: "tally")
    f.answers["app remove tally"] = ["@OK app remove tally", "@APP not removed: running"]
    await #expect(throws: FigosError.notRemoved("running")) { try await figosRemove(f, id: "tally") }
    f.answers["app remove nope"] = ["@ERR busy"]
    await #expect(throws: FigosError.refused("busy")) { try await figosRemove(f, id: "nope") }
    await #expect(throws: FigosError.lineTooLong) { try await figosRemove(f, id: String(repeating: "x", count: 120)) }
}

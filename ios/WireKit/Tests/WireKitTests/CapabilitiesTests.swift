import Foundation
import Testing
@testable import WireKit

/// A stub 73 watch: CAPS, LIST and INFO, and a count of the INFO requests.
final class CapsWatch: Requester, @unchecked Sendable {
    var stub = Data([0, 73, 0, 0, 0, 3, modelWp3])
    var caps: Data
    var used: [Int: Data] = [:]
    var infos: [Int] = []
    var lists: [Int] = []

    init(caps: Data) { self.caps = caps }

    func call(_ c2: UInt16, _ payload: Data, timeout: Duration) async throws -> Data {
        let arg = Int(payload[payload.startIndex])
        switch c2 {
        case Cmd.info where arg == Int(stubSlot): return stub
        case Cmd.info where arg == 0xFC: return Data([Status.badRequest.rawValue]) // not figOS
        case Cmd.info:
            infos.append(arg)
            return Data([0]) + (used[arg] ?? Data())
        case Cmd.caps: return caps
        case Cmd.list:
            lists.append(arg)
            let slots = Int(caps[caps.startIndex + 3])
            let from = used.keys.filter { $0 >= arg && $0 < slots }.sorted()
            let page = from.prefix(24), rest = from.dropFirst(24)
            var r = Data([0, UInt8(slots), UInt8(rest.first ?? slots), UInt8(page.count)])
            for slot in page {
                r.append(UInt8(slot))
                r.le(parseHeader(used[slot]!)!.crc)
            }
            return r
        default:
            Issue.record("unexpected \(String(format: "%04X", c2))")
            return Data([Status.badRequest.rawValue])
        }
    }
}

/// The CAPS reply of a Watch 3 Pro stub 73 build: 128 slots, 24 pages, 128 order fields, the features of caps.rs.
let wp3Caps = hex("0001028018" + "80" + "ff020000" + "49000000" + "f207fa317ef83800" + "00000000")

func app(_ name: String, crc: UInt32) -> Data {
    var h = Data(header)
    let bytes = Array(name.utf8)
    h.replaceSubrange(8..<32, with: bytes + [UInt8](repeating: 0, count: 24 - bytes.count))
    h.replaceSubrange(48..<52, with: withUnsafeBytes(of: crc.littleEndian) { Data($0) })
    return h
}

@Test func capsReplyParses() throws {
    let c = try #require(Capabilities.parse(wp3Caps))
    #expect(c.appSlots == 128 && c.pageSlots == 24 && c.orderFields == 128)
    #expect(c.features.contains([.push, .appFeatures, .pages, .pageList, .notificationIcons, .codeWidget, .appList]))
    #expect(!c.features.contains(.health))
    #expect(c.build == "f207fa317ef83800")
    #expect(c.reported)
    #expect(Capabilities.parse(Data([1])) == nil, "BadRequest")
    var newer = wp3Caps
    newer[1] = 2
    #expect(Capabilities.parse(newer) == nil, "a layout this app doesn't read")
}

@Test func olderStubsKeepTheirRules() {
    let wp3 = Capabilities.derived(stub: 72, model: modelWp3)
    #expect(wp3.appSlots == 128 && wp3.pageSlots == maxPages && !wp3.reported)
    #expect(wp3.features.contains([.pages, .pageList, .notificationIcons, .codeWidget]) && !wp3.features.contains(.appList))
    #expect(Capabilities.derived(stub: 69, model: modelWp3).pageSlots == 8)
    #expect(Capabilities.derived(stub: 68, model: modelWp3).pageSlots == 0)
    let wp2 = Capabilities.derived(stub: 72, model: modelWp2)
    #expect(wp2.appSlots == 24 && wp2.pageSlots == 0 && wp2.features.contains([.pro2Faces, .health]) && !wp2.features.contains(.pages))
    #expect(Capabilities.derived(stub: 9, model: modelWp2).features == [.push])
}

@Test func stub72IsNeverAskedForCaps() async throws {
    let w = FakeWatch()
    w.stub = Data([0, 72, 0, 0, 0, 3, modelWp3])
    let s = try #require(try await readLoader(w))
    #expect(s.capabilities == .derived(stub: 72, model: modelWp3))
    #expect(s.slots == 128)
}

@Test func listReadsOnlyUsedSlots() async throws {
    let w = CapsWatch(caps: wp3Caps)
    w.used = [0: app("clock", crc: 1), 40: app("ask", crc: 2), 127: app("home", crc: 3)]
    let s = try #require(try await readLoader(w))
    #expect(s.capabilities.reported && s.slots == 128)
    #expect(s.apps.keys.sorted() == [0, 40, 127])
    #expect(w.infos == [0, 40, 127, loaderSlot], "no INFO for the 125 empty slots")
    #expect(w.lists == [0])
}

@Test func knownHeadersSkipInfo() async throws {
    let w = CapsWatch(caps: wp3Caps)
    w.used = [0: app("clock", crc: 1), 40: app("ask", crc: 2), 127: app("home", crc: 3)]
    let known = [0: parseHeader(app("clock", crc: 1))!, 40: parseHeader(app("ask", crc: 9))!, 5: parseHeader(app("gone", crc: 4))!]
    let s = try #require(try await readLoader(w, known: known))
    #expect(w.infos == [40, 127, loaderSlot], "clock is unchanged; ask has a new build; home is new")
    #expect(s.apps[5] == nil, "an app removed on the watch is gone from the list")
    #expect(s.apps[40]?.crc == 2)
}

@Test func listPagesPastTwentyFour() async throws {
    let w = CapsWatch(caps: wp3Caps)
    for slot in stride(from: 0, to: 128, by: 2) { w.used[slot] = app("a\(slot)", crc: UInt32(slot) + 100) }
    let crcs = try await readAppList(w)
    #expect(crcs.count == 64)
    #expect(w.lists == [0, 48, 96])
}

@Test func installFindsFreeSlotWithList() async throws {
    let w = CapsWatch(caps: wp3Caps)
    w.used = [0: app("clock", crc: 1)]
    let caps = try #require(Capabilities.parse(wp3Caps))
    let (apps, read) = try await readApps(w, capabilities: caps)
    #expect(apps.count == 1 && read == 1)
}

/// capabilities-vectors.json: tools/capabilities-vectors.py, from the SDK's own wp2apps.install parser. Android reads
/// the same file.
private struct CapsVectors: Decodable {
    struct Caps: Decodable {
        let hex: String; let appSlots: Int; let pageSlots: Int; let orderFields: Int; let features: UInt32; let build: String?
    }
    struct Page: Decodable { let hex: String; let slots: Int; let next: Int; let crcs: [String: UInt32] }
    struct Derived: Decodable { let stub: UInt32; let model: UInt8; let appSlots: Int }
    let caps: [Caps]; let pages: [Page]; let derived: [Derived]
}

@Test func capabilitiesMatchSDK() throws {
    let url = try #require(Bundle.module.url(forResource: "capabilities-vectors", withExtension: "json"))
    let v = try JSONDecoder().decode(CapsVectors.self, from: Data(contentsOf: url))
    for c in v.caps {
        let got = try #require(Capabilities.parse(hex(c.hex)))
        #expect(got.appSlots == c.appSlots && got.pageSlots == c.pageSlots && got.orderFields == c.orderFields, "\(c.hex)")
        #expect(got.features.rawValue == c.features && got.build == c.build, "\(c.hex)")
    }
    for p in v.pages {
        let got = try #require(AppListPage.parse(hex(p.hex)))
        #expect(got.slots == p.slots && got.next == p.next)
        #expect(got.crcs == Dictionary(uniqueKeysWithValues: p.crcs.map { (Int($0.key)!, $0.value) }))
    }
    for d in v.derived {
        let got = Capabilities.derived(stub: d.stub, model: d.model)
        #expect(got.appSlots == d.appSlots, "stub \(d.stub) model \(d.model)")
    }
}

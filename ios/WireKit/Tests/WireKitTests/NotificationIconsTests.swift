import Foundation
import Testing
@testable import WireKit

/// Made by tools/notification-icons-vectors.py straight from the wire spec: fnv1a32 and a 4-icon pack. Android reads the
/// same file.
struct NotificationIconsVectors: Decodable {
    struct Icon: Decodable { let id, name: String; let pixel: UInt16 }
    struct Pack: Decodable { let icons: [Icon]; let head_hex: String; let size: Int; let crc32: UInt32 }
    let fnv1a32: [[Hash]]
    let pack: Pack

    enum Hash: Decodable {
        case text(String), value(UInt32)
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) { self = .text(s) } else { self = .value(try c.decode(UInt32.self)) }
        }
    }

    static let shared: NotificationIconsVectors = {
        let url = Bundle.module.url(forResource: "notification-icons-vectors", withExtension: "json")!
        return try! JSONDecoder().decode(NotificationIconsVectors.self, from: Data(contentsOf: url))
    }()
}

private let nv = NotificationIconsVectors.shared

private func solid(_ id: String, _ name: String = "x", pixel: UInt16 = 0) -> IconPack.Icon {
    var pixels = Data()
    for _ in 0..<IconPack.size * IconPack.size { pixels.le(pixel) }
    return IconPack.Icon(id: id, name: name, pixels: pixels)
}

@Test func fnv1a32KnownVectors() {
    for pair in nv.fnv1a32 {
        guard case .text(let text) = pair[0], case .value(let want) = pair[1] else { Issue.record("bad vector"); continue }
        #expect(IconPack.fnv1a32(text) == want, "\(text)")
    }
}

@Test func packMatchesTheSpec() throws {
    let icons = nv.pack.icons.map { solid($0.id, $0.name, pixel: $0.pixel) }
    let pack = try IconPack.build(icons)
    let head = hex(nv.pack.head_hex)
    #expect(pack.count == nv.pack.size)
    #expect(pack.prefix(head.count) == head)
    #expect(crc32(pack) == nv.pack.crc32)
}

@Test func packHeaderAndSorting() throws {
    let ids = ["b.two", "a.one", "c.three"]
    let pack = try IconPack.build(ids.map { solid($0) })
    #expect(pack.prefix(4) == Data("WPIC".utf8))
    #expect(pack.le(UInt16.self, at: 4) == 1)
    #expect(pack.le(UInt16.self, at: 6) == 3)
    #expect(pack.le(UInt16.self, at: 8) == 48)
    #expect(pack.le(UInt16.self, at: 10) == 1)
    #expect(pack.le(UInt32.self, at: 12) == 0)
    let hashes = (0..<3).map { pack.le(UInt32.self, at: 16 + 40 * $0) }
    #expect(hashes == ids.map(IconPack.fnv1a32).sorted())
    let offsets = (0..<3).map { Int(pack.le(UInt32.self, at: 20 + 40 * $0)) }
    #expect(offsets == [136, 136 + 4608, 136 + 2 * 4608])
    #expect(pack.count == 136 + 3 * 4608)
}

@Test func pixelsFollowTheirEntry() throws {
    let pack = try IconPack.build([solid("a.one", pixel: 0x1234), solid("b.two", pixel: 0xABCD)])
    for entry in 0..<2 {
        let hash = pack.le(UInt32.self, at: 16 + 40 * entry)
        let offset = Int(pack.le(UInt32.self, at: 20 + 40 * entry))
        let want: UInt16 = hash == IconPack.fnv1a32("a.one") ? 0x1234 : 0xABCD
        #expect(pack.le(UInt16.self, at: offset) == want)
        #expect(pack.le(UInt16.self, at: offset + 4606) == want)
    }
}

@Test func namesTrimOnACharacter() {
    #expect(IconPack.trimmed("WhatsApp") == Data("WhatsApp".utf8))
    #expect(IconPack.trimmed(String(repeating: "a", count: 40)).count == 31)
    // two-byte letters: 15 fit in 31 bytes, the 16th would split
    let cyrillic = IconPack.trimmed(String(repeating: "Щ", count: 20))
    #expect(cyrillic.count == 30)
    #expect(String(data: cyrillic, encoding: .utf8) == String(repeating: "Щ", count: 15))
    // a four-byte character that would straddle the limit is left out whole
    let emojiLast = IconPack.trimmed(String(repeating: "a", count: 29) + "\u{1F600}")
    #expect(emojiLast == Data(String(repeating: "a", count: 29).utf8))
}

@Test func shortNames() {
    #expect(IconPack.shortName("Signal - Private Messenger") == "Signal")
    #expect(IconPack.shortName("Threads: Share Ideas") == "Threads")
    #expect(IconPack.shortName("WhatsApp Messenger") == "WhatsApp Messenger")
    #expect(IconPack.shortName(":odd") == ":odd")
}

@Test func refusesCollisionsAndBadInput() {
    // "costarring" and "liquid" share an FNV-1a 32 hash
    #expect(IconPack.fnv1a32("costarring") == IconPack.fnv1a32("liquid"))
    #expect(throws: IconPack.Failure.collision("costarring", "liquid")) {
        try IconPack.build([solid("costarring"), solid("liquid")])
    }
    #expect(throws: IconPack.Failure.empty) { try IconPack.build([]) }
    #expect(throws: IconPack.Failure.tooMany(129)) { try IconPack.build((0..<129).map { solid("app.\($0)") }) }
    #expect(throws: IconPack.Failure.badPixels("a")) { try IconPack.build([IconPack.Icon(id: "a", name: "a", pixels: Data(count: 10))]) }
    #expect(throws: Never.self) { try IconPack.build((0..<128).map { solid("app.\($0)") }) }
}

@Test func rgb565OverBlack() {
    #expect(IconPack.rgb565(255, 255, 255) == 0xFFFF)
    #expect(IconPack.rgb565(255, 0, 0) == 0xF800)
    #expect(IconPack.rgb565(0, 255, 0) == 0x07E0)
    #expect(IconPack.rgb565(0, 0, 0) == 0)
    // a transparent white pixel is black; half alpha is half bright
    let d = IconPack.pixels(rgba: [255, 255, 255, 0, 255, 255, 255, 128, 0, 0, 255, 255])
    #expect([d.le(UInt16.self, at: 0), d.le(UInt16.self, at: 2), d.le(UInt16.self, at: 4)] == [0, IconPack.rgb565(128, 128, 128), 0x001F])
}

/// SEEN scripted: the stub's list, or BadRequest as a stub before 31 answers.
final class FakeSeen: Requester, @unchecked Sendable {
    var ids: [String] = []
    var old = false
    var asked: [UInt8] = []

    func call(_ c2: UInt16, _ payload: Data, timeout: Duration) async throws -> Data {
        guard c2 == Cmd.seen, payload.count == 1 else { return Data([Status.badRequest.rawValue]) }
        if old { return Data([Status.badRequest.rawValue]) }
        let index = Int(payload[payload.startIndex])
        asked.append(UInt8(index))
        guard index < ids.count else { return Data([0, UInt8(ids.count), 0]) }
        let id = Data(ids[index].utf8)
        return Data([0, UInt8(ids.count), UInt8(id.count)]) + id
    }
}

@Test func seenReadsEveryIndex() async throws {
    let f = FakeSeen()
    f.ids = ["net.whatsapp.WhatsApp", "com.apple.MobileSMS", "org.whispersystems.signal"]
    #expect(try await seenApps(f) == f.ids)
    #expect(f.asked == [0, 1, 2])
}

@Test func seenEmptyAndOld() async throws {
    let f = FakeSeen()
    #expect(try await seenApps(f).isEmpty)
    #expect(f.asked == [0])
    f.old = true
    await #expect(throws: InstallError.refused(Status.badRequest.rawValue)) { try await seenApps(f) }
}

@Test func iconPackGoesToItsSlot() async throws {
    let f = FakeInstaller()
    f.stub = Data([0, 31, 0, 0, 0, 4, modelWp3])
    let pack = try IconPack.build([solid("a.one"), solid("b.two")])
    nonisolated(unsafe) var seen: [Double] = []
    try await installIconPack(f, pack: pack) { seen.append($0) }
    let writes = f.calls.filter { $0.0 != Cmd.info }
    var begin = Data([0xF9])
    begin.le(UInt32(pack.count))
    begin.le(crc32(pack))
    #expect(writes.first?.0 == Cmd.begin && writes.first?.1 == begin)
    #expect(writes.dropFirst().dropLast().allSatisfy { $0.0 == Cmd.dataWp3 })
    #expect(writes.count == 2 + (pack.count + 127) / 128)
    #expect(writes.last?.0 == Cmd.end)
    #expect(seen.last == 1)
    await #expect(throws: InstallError.notAPackage) { try await installIconPack(f, pack: Data("WP2A".utf8)) { _ in } }
    try await removeIconPack(f)
    #expect(f.calls.last.map { [$0.0] + [UInt16($0.1[0])] } == [Cmd.delete, 0xF9])
}

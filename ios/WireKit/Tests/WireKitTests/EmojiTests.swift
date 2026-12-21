import Foundation
import Testing
@testable import WireKit

/// emoji-vectors.json: the requests the SDK's `wp2apps emoji install` / `remove` send (tools/emoji-vectors.py).
private struct EmojiVectors: Decodable {
    struct Refused: Decodable { var stub_reply_hex, note: String }
    var slot: Int
    var stub: UInt32
    var pack_hex, stub_reply_hex: String
    var install, remove: [[Call]]
    var refused: [Refused]

    enum Call: Decodable {
        case c2(UInt16), hex(String)
        init(from d: Decoder) throws {
            let c = try d.singleValueContainer()
            if let n = try? c.decode(UInt16.self) { self = .c2(n) } else { self = .hex(try c.decode(String.self)) }
        }
    }

    static let shared: EmojiVectors = {
        let url = Bundle.module.url(forResource: "emoji-vectors", withExtension: "json")!
        return try! JSONDecoder().decode(EmojiVectors.self, from: Data(contentsOf: url))
    }()
}

private func pairs(_ calls: [[EmojiVectors.Call]]) -> [String] {
    calls.map { c in
        guard case .c2(let op) = c[0], case .hex(let h) = c[1] else { return "?" }
        return String(format: "%04x ", op) + h
    }
}

private func writes(_ f: FakeInstaller) -> [String] {
    f.calls.filter { $0.0 != Cmd.info }.map { String(format: "%04x ", $0.0) + $0.1.hexString }
}

@Test func emojiInstallMatchesPython() async throws {
    let v = EmojiVectors.shared
    #expect(v.slot == emojiSlot && v.stub == emojiStub)
    let f = FakeInstaller()
    f.stub = hex(v.stub_reply_hex)
    nonisolated(unsafe) var seen: [Double] = []
    try await installEmoji(f, pack: hex(v.pack_hex)) { seen.append($0) }
    #expect(writes(f) == pairs(v.install))
    #expect(seen.last == 1)
}

@Test func emojiRemoveMatchesPython() async throws {
    let f = FakeInstaller()
    try await removeEmoji(f)
    #expect(writes(f) == pairs(EmojiVectors.shared.remove))
}

@Test func emojiRefusedBeforeWriting() async throws {
    let v = EmojiVectors.shared
    for r in v.refused {
        let f = FakeInstaller()
        f.stub = hex(r.stub_reply_hex)
        await #expect(throws: EmojiError.self, "\(r.note)") { try await installEmoji(f, pack: hex(v.pack_hex)) { _ in } }
        #expect(writes(f).isEmpty, "\(r.note)")
    }
    // a pack that needs a newer stub than the watch's
    let f = FakeInstaller()
    f.stub = hex(v.stub_reply_hex)
    await #expect(throws: EmojiError.stubTooOld(have: 15, need: 16)) { try await installEmoji(f, pack: hex(v.pack_hex), need: 16) { _ in } }
    #expect(emojiRefusal(Stub(version: 15, abiMinor: 4, model: modelWp3)) == .wrongModel)
    #expect(emojiRefusal(Stub(version: 20, abiMinor: 4), need: 3) == nil)
}

@Test func emojiPackDecodes() throws {
    // the store's record of 2026-12-19, as /api/collections/emoji_packs/records returns it
    let json = #"""
    {"items":[{"author":"Twitter, Inc. and other Twemoji contributors","collectionId":"pbc_3224891658","collectionName":"emoji_packs","created":"2026-12-19 11:24:19.563Z","description":"# Twemoji emoji pack\n","file":"pack_vwys44ovr4.font","glyphs":525,"id":"ntut58u4z4pbu5f","licence":"Graphics CC-BY 4.0 (Twemoji 16.0.1).","name":"Twemoji","published":true,"size":1425916,"slug":"twemoji","source":"https://github.com/fmctools/apps/tree/main/emoji/twemoji","stub":15,"summary":"Colour emoji","updated":"2026-12-19 12:04:33.784Z","version":"16.0.1"},
     {"collectionId":"c","id":"x","slug":"bare","name":"Bare","file":"f.font"}],"page":1,"perPage":30,"totalItems":2,"totalPages":1}
    """#
    let packs = try EmojiPack.page(Data(json.utf8))
    #expect(packs.count == 2)
    let p = packs[0]
    #expect((p.slug, p.name, p.version, p.glyphs, p.size, p.stub) == ("twemoji", "Twemoji", "16.0.1", 525, 1425916, 15))
    #expect(p.licence.hasPrefix("Graphics CC-BY 4.0"))
    #expect(p.fileURL(URL(string: "https://fmc.tools")!).absoluteString
            == "https://fmc.tools/api/files/pbc_3224891658/ntut58u4z4pbu5f/pack_vwys44ovr4.font")
    #expect(packs[1].stub == emojiStub && packs[1].licence == "")
}

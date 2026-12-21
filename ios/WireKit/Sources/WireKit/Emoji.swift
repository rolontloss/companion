import Foundation

// Emoji packs (cmf-watch-sdk docs/emoji.md, src/wp2apps/emoji.py): the raw emoji28.font, not a package, over the
// install commands into slot 0xFD; DELETE 0xFD brings the stock 52 back. Stub 15, Watch Pro 2 only (the Watch 3 Pro
// stub refuses the slot). The font opens at boot: either applies at the next restart (`KSession.reboot`).

public let emojiSlot = 0xFD
/// The first stub with the emoji slot (an older one answers BadRequest).
public let emojiStub: UInt32 = 15

public enum EmojiError: Error, Equatable {
    /// Not a Watch Pro 2.
    case wrongModel
    /// The stub is older than the pack needs.
    case stubTooOld(have: UInt32, need: UInt32)
}

/// Why `stub` can't take a pack that needs stub `need` (the store's `stub`), nil when it can.
public func emojiRefusal(_ stub: Stub, need: UInt32 = emojiStub) -> EmojiError? {
    if stub.model != modelWp2 { return .wrongModel }
    let need = max(need, emojiStub)
    return stub.version < need ? .stubTooOld(have: stub.version, need: need) : nil
}

/// Uploads `pack` into the emoji slot; it shows after the watch restarts. Cancelling stops between requests.
public func installEmoji(_ s: Requester, pack: Data, need: UInt32 = emojiStub,
                         progress: (Double) -> Void) async throws {
    let info = try await stubInfo(s)
    if let refusal = emojiRefusal(info, need: need) { throw refusal }
    try await upload(s, slot: emojiSlot, file: pack, model: info.model, progress: progress)
}

/// Deletes the pack: the stock emoji after the next restart.
public func removeEmoji(_ s: Requester) async throws {
    try await remove(s, slot: emojiSlot)
}

/// A pack in the store (fmc.tools `emoji_packs`, listed where `published = true`).
public struct EmojiPack: Decodable, Identifiable, Equatable, Sendable {
    public var id, collectionId, slug, name, file: String
    public var summary = "", description = "", version = "", author = "", source = "", licence = ""
    public var size = 0, glyphs = 0
    /// The lowest stub it installs on.
    public var stub: UInt32 = emojiStub

    /// The font: `/api/files/{collectionId}/{id}/{file}` on `base`.
    public func fileURL(_ base: URL) -> URL { base.appending(path: "api/files/\(collectionId)/\(id)/\(file)") }

    enum CodingKeys: CodingKey {
        case id, collectionId, slug, name, file, summary, description, version, author, source, licence, size, glyphs, stub
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func opt<T: Decodable>(_ k: CodingKeys, _ fallback: T) throws -> T { try c.decodeIfPresent(T.self, forKey: k) ?? fallback }
        (id, collectionId, slug, name, file) = (try c.decode(String.self, forKey: .id), try c.decode(String.self, forKey: .collectionId),
                                                try c.decode(String.self, forKey: .slug), try c.decode(String.self, forKey: .name),
                                                try c.decode(String.self, forKey: .file))
        (summary, description, version) = (try opt(.summary, ""), try opt(.description, ""), try opt(.version, ""))
        (author, source, licence) = (try opt(.author, ""), try opt(.source, ""), try opt(.licence, ""))
        (size, glyphs, stub) = (try opt(.size, 0), try opt(.glyphs, 0), try opt(.stub, emojiStub))
    }

    /// The `items` of a records page.
    public static func page(_ json: Data) throws -> [EmojiPack] {
        struct Page: Decodable { var items: [EmojiPack] }
        return try JSONDecoder().decode(Page.self, from: json).items
    }
}

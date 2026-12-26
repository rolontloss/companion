import Foundation

// Notification icons on a Watch 3 Pro (stub 39): the stub keeps the ids of the apps whose notifications it has shown
// (ANCS AppIdentifier, the iPhone app's bundle id) and asks the phone for nothing else. The phone reads that list with
// SEEN and installs an icon pack ("WPIC") to the stub's own slot 0xF9 with BEGIN/DATA/END, the same CRC and chunks as
// an app package but without the package header. The ids are personal data: they stay on the phone and the watch.

/// The stub's slot for the icon pack (`/NAND:/wp2apps/T.pkg`).
public let iconSlot = 0xF9

/// The first stub that answers SEEN and takes an icon pack.
public let notificationIconsStub: UInt32 = 39

/// The app ids the watch has seen notifications from, in the stub's order (at most 128). An older stub answers
/// SEEN with BadRequest: `InstallError.refused(Status.badRequest.rawValue)`.
public func seenApps(_ s: Requester) async throws -> [String] {
    var ids: [String] = []
    var count = 1
    var index = 0
    while index < count, index <= 0xFF {
        // [count u8, len u8, id]: past the end the stub answers [count, 0]
        let r = try check(try await s.call(Cmd.seen, Data([UInt8(index)])))
        guard r.count >= 2 else { throw InstallError.refused(0xFE) }
        count = Int(r[r.startIndex])
        let length = Int(r[r.startIndex + 1])
        guard index < count else { break }
        guard length <= IconPack.idMax, r.count >= 2 + length else { throw InstallError.refused(0xFE) }
        if length > 0 { ids.append(String(decoding: r.dropFirst(2).prefix(length), as: UTF8.self)) }
        index += 1
    }
    return ids
}

/// Installs `pack` (`IconPack.build`) to the icon slot; the stub uses it at END, without a restart.
public func installIconPack(_ s: Requester, pack: Data, progress: @Sendable (Double) -> Void) async throws {
    guard pack.prefix(4) == IconPack.magic else { throw InstallError.notAPackage }
    let info = try await stubInfo(s)
    try await send(s, pack, slot: iconSlot, model: info.model, progress: progress)
}

/// Removes the icon pack: the watch goes back to its own notification icons.
public func removeIconPack(_ s: Requester) async throws {
    try await remove(s, slot: iconSlot)
}

/// The icon pack file. All little-endian: a 16-byte header ("WPIC", version 1, count, size 48, format 1 = RGB565,
/// 4 zero bytes), then per icon a 40-byte index entry (fnv1a32 of the id, the offset of its pixels from the file's
/// start, the name's length and 31 bytes of UTF-8 name) sorted by hash, then each icon's 48 x 48 RGB565 pixels.
public enum IconPack {
    public static let size = 48
    public static let maxIcons = 128
    /// Name bytes on the watch.
    public static let nameMax = 31
    /// Id bytes the stub keeps; it skips longer ones.
    public static let idMax = 62
    public static let pixelBytes = size * size * 2
    static let magic = Data("WPIC".utf8)
    static let headerSize = 16, entrySize = 40

    public struct Icon: Equatable, Sendable {
        public var id: String
        public var name: String
        /// `size` x `size` RGB565, little-endian, row by row.
        public var pixels: Data

        public init(id: String, name: String, pixels: Data) {
            (self.id, self.name, self.pixels) = (id, name, pixels)
        }
    }

    public enum Failure: Error, Equatable {
        case empty
        case tooMany(Int)
        /// An icon whose pixels aren't `pixelBytes` long.
        case badPixels(String)
        /// Two ids with the same fnv1a32: the watch couldn't tell them apart.
        case collision(String, String)
    }

    /// FNV-1a, 32 bits, over the id's UTF-8 bytes.
    public static func fnv1a32(_ bytes: some Sequence<UInt8>) -> UInt32 {
        bytes.reduce(0x811C_9DC5) { ($0 ^ UInt32($1)) &* 0x0100_0193 }
    }

    public static func fnv1a32(_ id: String) -> UInt32 { fnv1a32(id.utf8) }

    /// The name's UTF-8 cut to at most `max` bytes, never inside a character.
    public static func trimmed(_ name: String, max: Int = nameMax) -> Data {
        var out = Data()
        for character in name {
            let bytes = Data(String(character).utf8)
            if out.count + bytes.count > max { break }
            out += bytes
        }
        return out
    }

    /// An App Store name as the watch shows it: up to the first " - " or ":" ("Signal - Private Messenger" is Signal).
    public static func shortName(_ name: String) -> String {
        var short = name
        for cut in [" - ", ":"] {
            if let range = short.range(of: cut) { short = String(short[..<range.lowerBound]) }
        }
        let trimmedName = short.trimmingCharacters(in: .whitespaces)
        return trimmedName.isEmpty ? name.trimmingCharacters(in: .whitespaces) : trimmedName
    }

    /// One pixel as RGB565, each channel rounded to its nearest step.
    public static func rgb565(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> UInt16 {
        let r5 = (UInt16(r) * 31 + 127) / 255, g6 = (UInt16(g) * 63 + 127) / 255, b5 = (UInt16(b) * 31 + 127) / 255
        return r5 << 11 | g6 << 5 | b5
    }

    /// RGBA bytes (straight alpha, row by row) as opaque RGB565 over black.
    public static func pixels(rgba: [UInt8]) -> Data {
        var out = Data(capacity: rgba.count / 2)
        for at in stride(from: 0, to: rgba.count - 3, by: 4) {
            let a = UInt16(rgba[at + 3])
            func over(_ c: UInt8) -> UInt8 { UInt8((UInt16(c) * a + 127) / 255) }
            out.le(rgb565(over(rgba[at]), over(rgba[at + 1]), over(rgba[at + 2])))
        }
        return out
    }

    /// The pack file: at most 128 icons, sorted by the hash of their ids.
    public static func build(_ icons: [Icon]) throws -> Data {
        guard !icons.isEmpty else { throw Failure.empty }
        guard icons.count <= maxIcons else { throw Failure.tooMany(icons.count) }
        if let bad = icons.first(where: { $0.pixels.count != pixelBytes }) { throw Failure.badPixels(bad.id) }
        let sorted = icons.map { (hash: fnv1a32($0.id), icon: $0) }.sorted { $0.hash < $1.hash }
        for (a, b) in zip(sorted, sorted.dropFirst()) where a.hash == b.hash {
            throw Failure.collision(a.icon.id, b.icon.id)
        }
        var out = magic
        out.le(UInt16(1))
        out.le(UInt16(icons.count))
        out.le(UInt16(size))
        out.le(UInt16(1))
        out.le(UInt32(0))
        let firstPixels = headerSize + entrySize * icons.count
        for (index, entry) in sorted.enumerated() {
            let name = trimmed(entry.icon.name)
            out.le(entry.hash)
            out.le(UInt32(firstPixels + index * pixelBytes))
            out.append(UInt8(name.count))
            out += name + Data(count: nameMax - name.count)
        }
        for entry in sorted { out += entry.icon.pixels }
        return out
    }
}

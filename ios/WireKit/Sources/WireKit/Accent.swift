import Foundation

/// The watch-wide accent color, kept by the App Loader (loader of 2026-12-18) and picked in the watch app `accent`.
/// The phone's choice goes into that app's store under key `accent`, the same store an `fmc://set` link writes; the
/// watch app reads it when it opens and applies it once. A custom color is stored as `#RRGGBB`. The palette mirrors `wp2_core::accent::COLORS` in
/// cmf-watch-sdk (docs/accent-color.md there).
public enum Accent {
    public static let package = "accent"
    public static let key = "accent"

    public struct Choice: Equatable, Sendable {
        public let name: String
        /// sRGB, nil for Follow face.
        public let rgb: UInt32?
    }

    public static let choices: [Choice] = [
        Choice(name: "Follow face", rgb: nil),
        Choice(name: "Orange", rgb: 0xFF4419),
        Choice(name: "Red", rgb: 0xFF4F6A),
        Choice(name: "Amber", rgb: 0xFFB000),
        Choice(name: "Green", rgb: 0x3DD68C),
        Choice(name: "Teal", rgb: 0x22CFE0),
        Choice(name: "Blue", rgb: 0x6AA2FF),
        Choice(name: "Violet", rgb: 0xB892FF),
        Choice(name: "Pink", rgb: 0xFF7FD0),
    ]

    /// The choice a stored value names, as the watch reads it: a name or "face" (any case), or 0 to 8.
    public static func choice(_ value: String) -> Int? {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.caseInsensitiveCompare("face") == .orderedSame { return 0 }
        if v.count == 1, let n = Int(v), choices.indices.contains(n) { return n }
        return choices.firstIndex { $0.name.caseInsensitiveCompare(v) == .orderedSame }
    }

    /// What the phone stores for a choice: its name.
    public static func value(_ choice: Int) -> Data? {
        choices.indices.contains(choice) ? Data(choices[choice].name.utf8) : nil
    }

    /// A custom color in a stored value, as the watch reads it (loader with setting version 2): `#22CFE0`, `#2CE`, or six
    /// hex digits without the `#`. nil for a choice's name or anything else.
    public static func hex(_ value: String) -> UInt32? {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard v.hasPrefix("#") || v.count == 6 else { return nil }
        var digits = Substring(v.hasPrefix("#") ? String(v.dropFirst()) : v)
        if digits.hasPrefix("0x") || digits.hasPrefix("0X") { digits = digits.dropFirst(2) }
        guard digits.allSatisfy(\.isHexDigit), let n = UInt32(digits, radix: 16) else { return nil }
        switch digits.count {
        case 6: return n
        case 3: return (n >> 8 & 0xF) * 0x110000 | (n >> 4 & 0xF) * 0x1100 | (n & 0xF) * 0x11
        default: return nil
        }
    }

    /// What the phone stores for a custom color: `#RRGGBB`.
    public static func value(rgb: UInt32) -> Data {
        Data(String(format: "#%06X", rgb & 0xFFFFFF).utf8)
    }

    /// The color as the watch draws it: its panel has 5 bits of red and blue and 6 of green, so the low bits go.
    public static func onWatch(_ rgb: UInt32) -> UInt32 {
        let r = (rgb >> 19 & 31), g = (rgb >> 10 & 63), b = (rgb >> 3 & 31)
        return ((r * 255 + 15) / 31) << 16 | ((g * 255 + 31) / 63) << 8 | (b * 255 + 15) / 31
    }

    /// WCAG contrast of the color against the black watch screen: 1 (black) to 21 (white). The palette's colors are
    /// all 6 or more.
    public static func contrastOnBlack(_ rgb: UInt32) -> Double {
        func lin(_ c: UInt32) -> Double {
            let v = Double(c) / 255
            return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let l = 0.2126 * lin(rgb >> 16 & 0xFF) + 0.7152 * lin(rgb >> 8 & 0xFF) + 0.0722 * lin(rgb & 0xFF)
        return (l + 0.05) / 0.05
    }
}

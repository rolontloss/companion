import Foundation
import Testing
@testable import WireKit

@Test func accentValuesRoundTrip() {
    for i in Accent.choices.indices {
        let v = String(data: Accent.value(i)!, encoding: .utf8)!
        #expect(Accent.choice(v) == i)
    }
    #expect(Accent.choice(" teal\n") == 5)
    #expect(Accent.choice("FACE") == 0)
    #expect(Accent.choice("8") == 8)
    #expect(Accent.choice("9") == nil)
    #expect(Accent.choice("Magenta") == nil)
    #expect(Accent.value(9) == nil)
    #expect(Accent.choices.count == 9)
}

@Test func accentValueIsAValidSetting() throws {
    // the same store and limits as an fmc://set link
    for i in Accent.choices.indices {
        #expect(settingValue(String(data: Accent.value(i)!, encoding: .utf8)!) != nil)
    }
    #expect(try storageKey(Data(Accent.key.utf8)) == Accent.key)
}

@Test func accentCustomHex() {
    #expect(Accent.hex("#22CFE0") == 0x22CFE0)
    #expect(Accent.hex(" 22cfe0 ") == 0x22CFE0)
    #expect(Accent.hex("#2CE") == 0x22CCEE)
    for bad in ["", "#", "#12345", "#1234567", "#GG0000", "123", "Teal", "Follow face"] {
        #expect(Accent.hex(bad) == nil, "\(bad)")
    }
    #expect(String(data: Accent.value(rgb: 0x22CFE0), encoding: .utf8) == "#22CFE0")
    #expect(Accent.hex(String(data: Accent.value(rgb: 0x0000FF), encoding: .utf8)!) == 0x0000FF)
    // a name never reads as a color, a color never as a choice
    #expect(Accent.choice("#22CFE0") == nil)
    #expect(settingValue("#22CFE0") != nil)
    // the watch drops the low bits: #800080 shows as #840084
    #expect(Accent.onWatch(0x800080) == 0x840084)
    #expect(Accent.onWatch(0xFFFFFF) == 0xFFFFFF)
    #expect(abs(Accent.contrastOnBlack(0xFFFFFF) - 21) < 0.01)
    #expect(abs(Accent.contrastOnBlack(0) - 1) < 0.01)
    for c in Accent.choices { if let rgb = c.rgb { #expect(Accent.contrastOnBlack(rgb) >= 6) } }
}

@Test func accentHexByLink() throws {
    // the # of a hex value goes in a link as %23
    let link = try #require(SettingLink.parse(URL(string: "fmc://set?app=accent&key=accent&value=%23800080")!))
    #expect(String(data: link.value, encoding: .utf8) == "#800080")
    #expect(Accent.hex(String(data: link.value, encoding: .utf8)!) == 0x800080)
}

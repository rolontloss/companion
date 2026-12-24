import Foundation
import Testing
@testable import WireKit

/// Made by tools/pages-vectors.py with the SDK's wp2apps.cards and wp2apps.install.
private struct PagesVectors: Decodable {
    struct Order: Decodable { let device, before: String; let pages: [Int]; let after: String?; let full: Bool? }
    struct Declared: Decodable { let hex: String; let flags: UInt8? }
    let order: [Order], declared: [Declared]
}

private func pagesVectors() throws -> PagesVectors {
    let url = Bundle.module.url(forResource: "pages-vectors", withExtension: "json")!
    return try JSONDecoder().decode(PagesVectors.self, from: Data(contentsOf: url))
}

@Test func pageOrderMatchesSdk() throws {
    for o in try pagesVectors().order {
        let f = CardFormat.of(o.device), before = try f.decode(hex(o.before))
        let got = f.withPages(before, o.pages)
        if o.full == true {
            #expect(got == nil, "\(o.before) \(o.pages)")
            continue
        }
        #expect(try got.map(f.encode) == hex(o.after!), "\(o.before) \(o.pages)")
        #expect(got.map(f.pages) == o.pages)
    }
}

@Test func declaredMatchesSdk() throws {
    for d in try pagesVectors().declared {
        #expect(try parseDeclared(hex(d.hex))?.rawValue == d.flags, "\(d.hex)")
    }
    #expect(throws: InstallError.refused(1)) { try parseDeclared(Data([1])) }
    #expect(throws: InstallError.notAPackage) { try parseDeclared(Data([0, 1, 2])) }
}

@Test func pageSlots() {
    let f = CardFormat.pro3
    #expect(f.pageSlot(.view(0x151)) == 0)
    #expect(f.pageSlot(.view(0x168)) == 23)
    #expect(f.pageSlot(.view(0x169)) == nil)
    #expect(f.pageSlot(.view(0x147)) == nil, "the Apps menu view is no page")
    #expect(f.pageSlot(.mapped(0x151)) == nil)
    #expect(CardFormat.pro2.pageSlot(.view(0xF9)) == 1)
}

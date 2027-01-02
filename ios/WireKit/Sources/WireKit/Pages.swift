import Foundation

// Watch apps as pages next to the face (cmf-watch-sdk docs/app-guide.md, "Page"). From stub 69 a Watch 3 Pro runs
// several, one app at a time: the page in view has the app, the others show its last screen till they are swiped in.
// On stub 69 the pages are view cards in the card list (Cards.swift), so the list's order is their order and they
// share its 8 cards with the watch's own. From stub 70 the stub keeps them apart (PAGES), one per app slot. The stub
// tells which apps declare a page: INFO with a second byte answers the header and then the app's declarations record.

/// The first Watch 3 Pro stub with several pages and INFO with the declarations.
public let pagesStub: UInt32 = 69
/// The first Watch 3 Pro stub that keeps the pages apart from the card list: any number, one per app slot.
public let pageListStub: UInt32 = 70
/// The page list holds 24 pages at most; any app slot the watch has may be one of them (cmf-watch-sdk docs/abi-1.4.md,
/// "128 app slots on the Watch 3 Pro": views 0x151 + slot, 0x151…0x1D0).
public let maxPages = 24
/// Slots a page can be for: 0…127 on a Watch 3 Pro from stub 71 (the Watch Pro 2 keeps its 24).
public let pageSlots = 128
/// INFO's second byte for the declarations record.
let infoFeatures: UInt8 = 1

/// What an app declares (`app_features!` in the SDK): the flags of its "WP2F" record.
public struct AppFeatures: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let widget = AppFeatures(rawValue: 1)
    public static let page = AppFeatures(rawValue: 2)
    public static let face = AppFeatures(rawValue: 4)
    public static let widgetFull = AppFeatures(rawValue: 8)
}

/// `status ‖ header (64) ‖ record (8)`: the record's flags; nil for an empty slot. A record without "WP2F" is no
/// declaration (an app built before them).
public func parseDeclared(_ r: Data) throws -> AppFeatures? {
    guard let s = r.first else { throw InstallError.refused(0xFF) }
    guard s == Status.ok.rawValue else { throw InstallError.refused(s) }
    if r.count == 1 { return nil }
    guard r.count == 1 + headerSize + 8 else { throw InstallError.notAPackage }
    let rec = r.suffix(8)
    return rec.prefix(4).elementsEqual("WP2F".utf8) ? AppFeatures(rawValue: rec[rec.startIndex + 4]) : []
}

/// What the app in `slot` declares, from the watch (stub 69 on a Watch 3 Pro; an older stub refuses it).
public func declared(_ s: Requester, slot: Int) async throws -> AppFeatures? {
    try parseDeclared(try await s.call(Cmd.info, Data([UInt8(slot), infoFeatures])))
}

extension CardFormat {
    /// The app slot whose page this card is.
    public func pageSlot(_ card: Card) -> Int? {
        guard case .view(let v) = card, v >= pageView, v < pageView + UInt16(self == .pro2 ? 24 : pageSlots) else { return nil }
        return Int(v - pageView)
    }

    /// The screens are a ring with the face in it (Cards.swift): the list's first card is one swipe left of the face and
    /// its last one swipe right. A Watch 3 Pro's own "Add page" puts pages last, a Watch Pro 2's first.
    var nearFaceLast: Bool { mapped }

    /// The apps' pages in the order a swipe from the face shows them.
    public func pages(_ list: CardList) -> [Int] {
        let slots = list.cards.compactMap(pageSlot)
        return nearFaceLast ? slots.reversed() : slots
    }

    /// The list with these pages, nearest the face first, and its other cards as they were. The pages stand together
    /// next to the face, as the watch's own "Add page" puts them. nil: more cards than the watch takes.
    public func withPages(_ list: CardList, _ slots: [Int]) -> CardList? {
        let rest = list.cards.filter { pageSlot($0) == nil }
        let pages = slots.map { Card.view(pageView + UInt16($0)) }
        let cards = nearFaceLast ? rest + pages.reversed() : pages + rest
        return cards.count <= CardList.maxCards ? CardList(wrap: list.wrap, cards: cards) : nil
    }
}


/// PAGES set: [1, n, the slots], nearest the face first.
public func encodePages(_ slots: [Int]) -> Data {
    Data([1, UInt8(slots.count)] + slots.map { UInt8($0) })
}

/// A PAGES reply, `status ‖ n ‖ n slots`: the pages, nearest the face first.
public func parsePages(_ r: Data) throws -> [Int] {
    let body = try check(r)
    guard let n = body.first, body.count == 1 + Int(n) else { throw InstallError.notAPackage }
    return body.dropFirst().map(Int.init)
}

/// The pages the stub keeps (stub 70), nearest the face first; every page the watch shows, also ones an older stub
/// left in the card list.
public func stubPages(_ s: Requester) async throws -> [Int] {
    try parsePages(try await s.call(Cmd.pages, Data([0])))
}

/// Sets the pages (stub 70) and returns them as the watch has them now.
public func setStubPages(_ s: Requester, _ slots: [Int]) async throws -> [Int] {
    precondition(slots.count <= maxPages && Set(slots).count == slots.count && slots.allSatisfy { (0..<pageSlots).contains($0) })
    return try parsePages(try await s.call(Cmd.pages, encodePages(slots)))
}

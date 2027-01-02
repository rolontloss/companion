package tools.fmc.companion.wire

// Watch apps as pages next to the face (cmf-watch-sdk docs/app-guide.md, "Page"); ported from WireKit Pages.swift.
// From stub 69 a Watch 3 Pro runs several, one app at a time. On stub 69 the pages are view cards in the card list
// (Cards.kt), so the list's order is their order and they share its 8 cards with the watch's own. From stub 70 the stub
// keeps them apart (PAGES), one per app slot. INFO with a second byte answers the header and then the app's
// declarations record.

/** The first Watch 3 Pro stub with several pages and INFO with the declarations. */
const val PAGES_STUB = 69L
/** The first Watch 3 Pro stub that keeps the pages apart from the card list: any number, one per app slot. */
const val PAGE_LIST_STUB = 70L
/** One page per app slot at most. */
const val MAX_PAGES = 24

/** Slots a page can be for: 0..127 on a Watch 3 Pro from stub 71 (cmf-watch-sdk docs/abi-1.4.md, views 0x151 + slot). */
const val PAGE_SLOTS = 128
/** INFO's second byte for the declarations record. */
private const val INFO_FEATURES = 1

/** What an app declares (`app_features!` in the SDK): the flags of its "WP2F" record. */
object AppFeatures {
    const val WIDGET = 1
    const val PAGE = 2
    const val FACE = 4
    const val WIDGET_FULL = 8
}

/** `status ‖ header (64) ‖ record (8)`: the record's flags; null for an empty slot. A record without "WP2F" is no
 * declaration (an app built before them), so 0. */
fun parseDeclared(r: ByteArray): Int? {
    val body = check(r)
    if (body.isEmpty()) return null
    if (body.size != 64 + 8) throw InstallError.NotAPackage
    val rec = body.copyOfRange(64, 72)
    return if (rec.copyOf(4).contentEquals("WP2F".toByteArray())) rec.u8(4) else 0
}

/** What the app in [slot] declares, from the watch (stub 69 on a Watch 3 Pro; an older stub refuses it). */
suspend fun declared(s: Requester, slot: Int): Int? = parseDeclared(s.call(Cmd.INFO, bytes(slot, INFO_FEATURES)))

/** The app slot whose page this card is. */
fun CardFormat.pageSlot(card: Card): Int? =
    (card as? Card.View)?.view?.takeIf { it >= pageView && it < pageView + (if (this == CardFormat.PRO2) 24 else PAGE_SLOTS) }?.let { it - pageView }

/** The screens are a ring with the face in it (Cards.kt): the list's first card is one swipe left of the face and its
 * last one swipe right. A Watch 3 Pro's own "Add page" puts pages last, a Watch Pro 2's first. */
private val CardFormat.nearFaceLast get() = this == CardFormat.PRO3

/** The apps' pages in the order a swipe from the face shows them. */
fun CardFormat.pages(list: CardList): List<Int> = list.cards.mapNotNull(::pageSlot).let { if (nearFaceLast) it.reversed() else it }

/** The list with these pages, nearest the face first, and its other cards as they were. The pages stand together next
 * to the face, as the watch's own "Add page" puts them. null: more cards than the watch takes. */
fun CardFormat.withPages(list: CardList, slots: List<Int>): CardList? {
    val rest = list.cards.filter { pageSlot(it) == null }
    val pages = slots.map { Card.View(pageView + it) }
    val cards = if (nearFaceLast) rest + pages.reversed() else pages + rest
    return if (cards.size <= CardList.MAX_CARDS) CardList(list.wrap, cards) else null
}

/** PAGES set: [1, n, the slots], nearest the face first. */
fun encodePages(slots: List<Int>): ByteArray = bytes(1, slots.size, *slots.toIntArray())

/** A PAGES reply, `status ‖ n ‖ n slots`: the pages, nearest the face first. */
fun parsePages(r: ByteArray): List<Int> {
    val body = check(r)
    if (body.isEmpty() || body.size != 1 + body.u8(0)) throw InstallError.NotAPackage
    return List(body.u8(0)) { body.u8(1 + it) }
}

/** The pages the stub keeps (stub 70), nearest the face first; every page the watch shows, also ones an older stub
 * left in the card list. */
suspend fun stubPages(s: Requester): List<Int> = parsePages(s.call(Cmd.PAGES, bytes(0)))

/** Sets the pages (stub 70) and returns them as the watch has them now. */
suspend fun setStubPages(s: Requester, slots: List<Int>): List<Int> {
    require(slots.size <= MAX_PAGES && slots.toSet().size == slots.size && slots.all { it in 0 until PAGE_SLOTS })
    return parsePages(s.call(Cmd.PAGES, encodePages(slots)))
}

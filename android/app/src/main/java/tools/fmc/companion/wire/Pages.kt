package tools.fmc.companion.wire

// Watch apps as pages next to the face (cmf-watch-sdk docs/app-guide.md, "Page"); ported from WireKit Pages.swift.
// From stub 41 a Watch 3 Pro runs several, one app at a time. The pages are view cards in the card list (Cards.kt), so
// the list's order is their order. INFO with a second byte answers the header and then the app's declarations record.

/** The first Watch 3 Pro stub with several pages and INFO with the declarations. */
const val PAGES_STUB = 41L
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

/** What the app in [slot] declares, from the watch (stub 41 on a Watch 3 Pro; an older stub refuses it). */
suspend fun declared(s: Requester, slot: Int): Int? = parseDeclared(s.call(Cmd.INFO, bytes(slot, INFO_FEATURES)))

/** The app slot whose page this card is. */
fun CardFormat.pageSlot(card: Card): Int? =
    (card as? Card.View)?.view?.takeIf { it >= pageView && it < pageView + 24 }?.let { it - pageView }

/** The watch shows the list's last card next to the face on a Watch 3 Pro, its first on a Watch Pro 2. */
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

package tools.fmc.companion.wire

import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull

class PagesTest {
    @Test fun pageOrderMatchesSdk() {
        val order = Vectors.pages.getJSONArray("order")
        for (i in 0 until order.length()) {
            val o = order.getJSONObject(i)
            val f = CardFormat.of(o.getString("device"))
            val before = f.decode(hex(o.getString("before")))
            val a = o.getJSONArray("pages")
            val pages = List(a.length()) { a.getInt(it) }
            val got = f.withPages(before, pages)
            if (o.optBoolean("full")) {
                assertNull(got, "$before $pages")
                continue
            }
            assertContentEquals(hex(o.getString("after")), f.encode(got!!))
            assertEquals(pages, f.pages(got))
        }
    }

    @Test fun declaredMatchesSdk() {
        val declared = Vectors.pages.getJSONArray("declared")
        for (i in 0 until declared.length()) {
            val d = declared.getJSONObject(i)
            val want = if (d.isNull("flags") || !d.has("flags")) null else d.getInt("flags")
            assertEquals(want, parseDeclared(hex(d.getString("hex"))), d.getString("hex"))
        }
        assertEquals(InstallError.Refused(1), assertFailsWith<InstallError.Refused> { parseDeclared(bytes(1)) })
        assertFailsWith<InstallError.NotAPackage> { parseDeclared(bytes(0, 1, 2)) }
    }

    @Test fun pageSlots() {
        val f = CardFormat.PRO3
        assertEquals(0, f.pageSlot(Card.View(0x151)))
        assertEquals(23, f.pageSlot(Card.View(0x168)))
        assertEquals(24, f.pageSlot(Card.View(0x169)))
        assertEquals(127, f.pageSlot(Card.View(0x1D0)))
        assertNull(f.pageSlot(Card.View(0x1D1)))
        assertEquals(23, CardFormat.PRO2.pageSlot(Card.View(0x10F)))
        assertNull(CardFormat.PRO2.pageSlot(Card.View(0x110)))
        assertNull(f.pageSlot(Card.View(0x147)), "the Apps menu view is no page")
        assertNull(f.pageSlot(Card.Mapped(0x151)))
        assertEquals(1, CardFormat.PRO2.pageSlot(Card.View(0xF9)))
    }

    @Test fun stubPageListMatchesSdk() {
        val v = Vectors.pages.getJSONObject("stubList")
        fun ints(a: org.json.JSONArray) = List(a.length()) { a.getInt(it) }
        val set = v.getJSONArray("set")
        for (i in 0 until set.length()) {
            val p = set.getJSONObject(i)
            assertContentEquals(hex(p.getString("hex")), encodePages(ints(p.getJSONArray("pages"))))
        }
        val replies = v.getJSONArray("replies")
        for (i in 0 until replies.length()) {
            val r = replies.getJSONObject(i)
            assertEquals(ints(r.getJSONArray("pages")), parsePages(hex(r.getString("hex"))), r.getString("hex"))
        }
        val bad = v.getJSONArray("bad")
        for (i in 0 until bad.length()) assertFailsWith<InstallError.NotAPackage> { parsePages(hex(bad.getString(i))) }
        assertEquals(InstallError.Refused(1), assertFailsWith<InstallError.Refused> { parsePages(bytes(1)) })
    }
}

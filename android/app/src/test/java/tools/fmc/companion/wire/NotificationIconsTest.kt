package tools.fmc.companion.wire

import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

/** SEEN scripted: the stub's list, or BadRequest as a stub before 39 answers. */
class FakeSeen : Requester {
    var ids = listOf<String>()
    var old = false
    val asked = mutableListOf<Int>()

    override suspend fun call(c2: Int, payload: ByteArray, timeoutMs: Long): ByteArray {
        if (c2 != Cmd.SEEN || payload.size != 1 || old) return bytes(Status.BAD_REQUEST.code)
        val index = payload.u8(0)
        asked += index
        if (index >= ids.size) return bytes(0, ids.size, 0)
        val id = ids[index].toByteArray()
        return bytes(0, ids.size, id.size) + id
    }
}

class NotificationIconsTest {
    private val v = Vectors.notificationIcons

    private fun solid(id: String, name: String = "x", pixel: Int = 0) =
        IconPack.Icon(id, name, ByteArray(IconPack.PIXEL_BYTES) { if (it % 2 == 0) pixel.toByte() else (pixel shr 8).toByte() })

    @Test fun fnv1a32KnownVectors() {
        val hashes = v.getJSONArray("fnv1a32")
        for (i in 0 until hashes.length()) {
            val pair = hashes.getJSONArray(i)
            assertEquals(pair.getLong(1), IconPack.fnv1a32(pair.getString(0)), pair.getString(0))
        }
    }

    @Test fun packMatchesTheSpec() {
        val p = v.getJSONObject("pack")
        val icons = p.getJSONArray("icons").let { a ->
            List(a.length()) { a.getJSONObject(it) }.map { solid(it.getString("id"), it.getString("name"), it.getInt("pixel")) }
        }
        val pack = IconPack.build(icons)
        val head = hex(p.getString("head_hex"))
        assertEquals(p.getInt("size"), pack.size)
        assertContentEquals(head, pack.copyOf(head.size))
        assertEquals(p.getLong("crc32"), crc32(pack))
    }

    @Test fun packHeaderAndSorting() {
        val ids = listOf("b.two", "a.one", "c.three")
        val pack = IconPack.build(ids.map { solid(it) })
        assertContentEquals("WPIC".toByteArray(), pack.copyOf(4))
        assertEquals(listOf(1, 3, 48, 1), listOf(4, 6, 8, 10).map { pack.le16(it) })
        assertEquals(0L, pack.le32(12))
        assertEquals(ids.map { IconPack.fnv1a32(it) }.sorted(), (0 until 3).map { pack.le32(16 + 40 * it) })
        assertEquals(listOf(136L, 136L + 4608, 136L + 2 * 4608), (0 until 3).map { pack.le32(20 + 40 * it) })
        assertEquals(136 + 3 * 4608, pack.size)
    }

    @Test fun pixelsFollowTheirEntry() {
        val pack = IconPack.build(listOf(solid("a.one", pixel = 0x1234), solid("b.two", pixel = 0xABCD)))
        for (entry in 0 until 2) {
            val want = if (pack.le32(16 + 40 * entry) == IconPack.fnv1a32("a.one")) 0x1234 else 0xABCD
            val offset = pack.le32(20 + 40 * entry).toInt()
            assertEquals(want, pack.le16(offset))
            assertEquals(want, pack.le16(offset + 4606))
        }
    }

    @Test fun namesTrimOnACharacter() {
        assertContentEquals("WhatsApp".toByteArray(), IconPack.trimmed("WhatsApp"))
        assertEquals(31, IconPack.trimmed("a".repeat(40)).size)
        // two-byte letters: 15 fit in 31 bytes, the 16th would split
        val cyrillic = IconPack.trimmed("Щ".repeat(20))
        assertEquals("Щ".repeat(15), String(cyrillic))
        // a four-byte character (a surrogate pair in Kotlin) that would straddle the limit is left out whole
        assertContentEquals("a".repeat(29).toByteArray(), IconPack.trimmed("a".repeat(29) + "\uD83D\uDE00"))
    }

    @Test fun refusesCollisionsAndBadInput() {
        // "costarring" and "liquid" share an FNV-1a 32 hash
        assertEquals(IconPack.fnv1a32("costarring"), IconPack.fnv1a32("liquid"))
        assertEquals(IconPack.Failure.Collision("costarring", "liquid"),
            assertFailsWith<IconPack.Failure.Collision> { IconPack.build(listOf(solid("costarring"), solid("liquid"))) })
        assertFailsWith<IconPack.Failure.Empty> { IconPack.build(emptyList()) }
        assertEquals(129, assertFailsWith<IconPack.Failure.TooMany> { IconPack.build((0 until 129).map { solid("app.$it") }) }.count)
        assertFailsWith<IconPack.Failure.BadPixels> { IconPack.build(listOf(IconPack.Icon("a", "a", ByteArray(10)))) }
        IconPack.build((0 until 128).map { solid("app.$it") })
    }

    @Test fun rgb565OverBlack() {
        assertEquals(listOf(0xFFFF, 0xF800, 0x07E0, 0), listOf(IconPack.rgb565(255, 255, 255), IconPack.rgb565(255, 0, 0),
            IconPack.rgb565(0, 255, 0), IconPack.rgb565(0, 0, 0)))
        // a transparent white pixel is black; half alpha is half bright
        val d = IconPack.pixels(intArrayOf(0x00FFFFFF, 0x80FFFFFF.toInt(), 0xFF0000FF.toInt()))
        assertEquals(listOf(0, IconPack.rgb565(128, 128, 128), 0x001F), listOf(0, 2, 4).map { d.le16(it) })
    }

    @Test fun seenReadsEveryIndex() = runBlocking {
        val f = FakeSeen().apply { ids = listOf("com.whatsapp", "org.thoughtcrime.securesms", "com.instagram.android") }
        assertEquals(f.ids, seenApps(f))
        assertEquals(listOf(0, 1, 2), f.asked)
    }

    @Test fun seenEmptyAndOld() = runBlocking {
        val f = FakeSeen()
        assertTrue(seenApps(f).isEmpty())
        assertEquals(listOf(0), f.asked)
        f.old = true
        assertEquals(Status.BAD_REQUEST.code, assertFailsWith<InstallError.Refused> { seenApps(f) }.status)
    }

    @Test fun iconPackGoesToItsSlot() = runBlocking {
        val f = FakeInstaller().apply { stub = bytes(0, 39, 0, 0, 0, 4, MODEL_WP3) }
        val pack = IconPack.build(listOf(solid("a.one"), solid("b.two")))
        val seen = mutableListOf<Double>()
        installIconPack(f, pack) { seen += it }
        val writes = f.calls.filter { it.first != Cmd.INFO }
        assertEquals(Cmd.BEGIN, writes.first().first)
        assertContentEquals(buf { u8(0xF9); le32(pack.size.toLong()); le32(crc32(pack)) }, writes.first().second)
        assertTrue(writes.drop(1).dropLast(1).all { it.first == Cmd.DATA_WP3 })
        assertEquals(2 + (pack.size + 127) / 128, writes.size)
        assertEquals(Cmd.END, writes.last().first)
        assertEquals(1.0, seen.last())
        assertFailsWith<InstallError.NotAPackage> { installIconPack(f, "WP2A".toByteArray()) {} }
        removeIconPack(f)
        assertEquals(Cmd.DELETE to 0xF9, f.calls.last().let { it.first to it.second.u8(0) })
    }
}

package tools.fmc.companion.wire

import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** emoji-vectors.json: the requests the SDK's `wp2apps emoji install` / `remove` send (tools/emoji-vectors.py). */
class EmojiTest {
    private val v = Vectors.emoji
    private val pack get() = hex(v.getString("pack_hex"))

    private fun pairs(a: JSONArray) = (0 until a.length()).map { a.getJSONArray(it).let { c -> "%04x ".format(c.getInt(0)) + c.getString(1) } }
    private fun writes(f: FakeInstaller) = f.calls.filter { it.first != Cmd.INFO }.map { "%04x ".format(it.first) + it.second.hex() }

    @Test fun installMatchesPython() = runBlocking {
        assertEquals(EMOJI_SLOT, v.getInt("slot"))
        assertEquals(EMOJI_STUB, v.getLong("stub"))
        val f = FakeInstaller().apply { stub = hex(v.getString("stub_reply_hex")) }
        val seen = mutableListOf<Double>()
        installEmoji(f, pack) { seen += it }
        assertEquals(pairs(v.getJSONArray("install")), writes(f))
        assertEquals(1.0, seen.last())
    }

    @Test fun removeMatchesPython() = runBlocking {
        val f = FakeInstaller()
        removeEmoji(f)
        assertEquals(pairs(v.getJSONArray("remove")), writes(f))
    }

    @Test fun refusedBeforeWriting() = runBlocking {
        val refused = v.getJSONArray("refused")
        for (i in 0 until refused.length()) {
            val f = FakeInstaller().apply { stub = hex(refused.getJSONObject(i).getString("stub_reply_hex")) }
            assertFailsWith<EmojiError> { installEmoji(f, pack) { } }
            assertTrue(writes(f).isEmpty(), refused.getJSONObject(i).getString("note"))
        }
        val f = FakeInstaller().apply { stub = hex(v.getString("stub_reply_hex")) }
        assertEquals(EmojiError.StubTooOld(15, 16), assertFailsWith<EmojiError> { installEmoji(f, pack, need = 16) { } })
        assertEquals(EmojiError.WrongModel, emojiRefusal(Stub(15, 4, MODEL_WP3)))
        assertNull(emojiRefusal(Stub(20, 4), need = 3))
    }

    @Test fun packDecodes() {
        // the store's record of 2026-12-19, as /api/collections/emoji_packs/records returns it
        val json = """{"items":[{"author":"Twitter, Inc. and other Twemoji contributors","collectionId":"pbc_3224891658","collectionName":"emoji_packs","created":"2026-12-19 11:24:19.563Z","description":"# Twemoji emoji pack\n","file":"pack_vwys44ovr4.font","glyphs":525,"id":"ntut58u4z4pbu5f","licence":"Graphics CC-BY 4.0 (Twemoji 16.0.1).","name":"Twemoji","published":true,"size":1425916,"slug":"twemoji","source":"https://github.com/fmctools/apps/tree/main/emoji/twemoji","stub":15,"summary":"Colour emoji","updated":"2026-12-19 12:04:33.784Z","version":"16.0.1"},
            {"collectionId":"c","id":"x","slug":"bare","name":"Bare","file":"f.font"}],"page":1,"perPage":30,"totalItems":2,"totalPages":1}"""
        val packs = EmojiPack.page(json)
        assertEquals(2, packs.size)
        val p = packs[0]
        assertEquals(listOf<Any>("twemoji", "Twemoji", "16.0.1", 525, 1425916L, 15L), listOf(p.slug, p.name, p.version, p.glyphs, p.size, p.stub))
        assertTrue(p.licence.startsWith("Graphics CC-BY 4.0"))
        assertEquals("https://fmc.tools/api/files/pbc_3224891658/ntut58u4z4pbu5f/pack_vwys44ovr4.font", p.fileUrl("https://fmc.tools"))
        assertEquals(EMOJI_STUB, packs[1].stub)
        assertEquals("", packs[1].licence)
    }
}

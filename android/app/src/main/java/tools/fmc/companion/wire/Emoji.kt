package tools.fmc.companion.wire

import org.json.JSONObject

// Emoji packs (cmf-watch-sdk docs/emoji.md, src/wp2apps/emoji.py): the raw emoji28.font, not a package, over the
// install commands into slot 0xFD; DELETE 0xFD brings the stock 52 back. Stub 15, Watch Pro 2 only (the Watch 3 Pro
// stub refuses the slot). The font opens at boot: either applies at the next restart (KSession.reboot).
// Port of ios/WireKit Emoji.swift.

const val EMOJI_SLOT = 0xFD
/** The first stub with the emoji slot (an older one answers BadRequest). */
const val EMOJI_STUB = 15L

sealed class EmojiError(message: String) : Exception(message) {
    /** Not a Watch Pro 2. */
    data object WrongModel : EmojiError("emoji packs need a Watch Pro 2")
    /** The stub is older than the pack needs. */
    data class StubTooOld(val have: Long, val need: Long) : EmojiError("emoji packs need stub $need; the watch has $have")
}

/** Why [stub] can't take a pack that needs stub [need] (the store's `stub`), null when it can. */
fun emojiRefusal(stub: Stub, need: Long = EMOJI_STUB): EmojiError? {
    if (stub.model != MODEL_WP2) return EmojiError.WrongModel
    val n = maxOf(need, EMOJI_STUB)
    return if (stub.version < n) EmojiError.StubTooOld(stub.version, n) else null
}

/** Uploads [pack] into the emoji slot; it shows after the watch restarts. Cancelling stops between requests. */
suspend fun installEmoji(s: Requester, pack: ByteArray, need: Long = EMOJI_STUB, progress: (Double) -> Unit) {
    val info = stubInfo(s)
    emojiRefusal(info, need)?.let { throw it }
    upload(s, EMOJI_SLOT, pack, info.model, progress)
}

/** Deletes the pack: the stock emoji after the next restart. */
suspend fun removeEmoji(s: Requester) = remove(s, EMOJI_SLOT)

/** A pack in the store (fmc.tools `emoji_packs`, listed where `published = true`). */
data class EmojiPack(val id: String, val collectionId: String, val slug: String, val name: String, val file: String,
                     val summary: String = "", val description: String = "", val version: String = "",
                     val author: String = "", val source: String = "", val licence: String = "",
                     val size: Long = 0, val glyphs: Int = 0,
                     /** The lowest stub it installs on. */
                     val stub: Long = EMOJI_STUB) {
    /** The font: `/api/files/{collectionId}/{id}/{file}` on [base]. */
    fun fileUrl(base: String) = "$base/api/files/$collectionId/$id/$file"

    companion object {
        /** The `items` of a records page. */
        fun page(json: String): List<EmojiPack> {
            val items = JSONObject(json).getJSONArray("items")
            return (0 until items.length()).map { i ->
                val r = items.getJSONObject(i)
                EmojiPack(r.getString("id"), r.getString("collectionId"), r.getString("slug"), r.getString("name"),
                    r.getString("file"), r.optString("summary"), r.optString("description"), r.optString("version"),
                    r.optString("author"), r.optString("source"), r.optString("licence"), r.optLong("size"),
                    r.optInt("glyphs"), r.optLong("stub", EMOJI_STUB))
            }
        }
    }
}

package tools.fmc.companion.wire

// Notification icons on a Watch 3 Pro (stub 31): the stub keeps the ids of the apps whose notifications it has shown
// and the phone reads that list with SEEN, then installs an icon pack ("WPIC") to the stub's own slot 0xF9 with
// BEGIN/DATA/END, the same CRC and chunks as an app package but without the package header. The ids are personal
// data: they stay on the phone and the watch. Port of ios/WireKit NotificationIcons.swift.

/** The stub's slot for the icon pack (`/NAND:/wp2apps/T.pkg`). */
const val ICON_SLOT = 0xF9

/** The first stub that answers SEEN and takes an icon pack. */
const val NOTIFICATION_ICONS_STUB = 31L

/** The app ids the watch has seen notifications from, in the stub's order (at most 128). An older stub answers SEEN
 *  with BadRequest: [InstallError.Refused] with [Status.BAD_REQUEST]. */
suspend fun seenApps(s: Requester): List<String> {
    val ids = mutableListOf<String>()
    var count = 1
    var index = 0
    while (index < count && index <= 0xFF) {
        // [count u8, len u8, id]: past the end the stub answers [count, 0]
        val r = check(s.call(Cmd.SEEN, bytes(index)))
        if (r.size < 2) throw InstallError.Refused(0xFE)
        count = r.u8(0)
        val length = r.u8(1)
        if (index >= count) break
        if (length > IconPack.ID_MAX || r.size < 2 + length) throw InstallError.Refused(0xFE)
        if (length > 0) ids += String(r, 2, length, Charsets.UTF_8)
        index++
    }
    return ids
}

/** Installs [pack] ([IconPack.build]) to the icon slot; the stub uses it at END, without a restart. */
suspend fun installIconPack(s: Requester, pack: ByteArray, progress: (Double) -> Unit) {
    if (pack.size < 4 || !pack.copyOf(4).contentEquals(IconPack.MAGIC)) throw InstallError.NotAPackage
    send(s, pack, ICON_SLOT, stubInfo(s).model, progress)
}

/** Removes the icon pack: the watch goes back to its own notification icons. */
suspend fun removeIconPack(s: Requester) = remove(s, ICON_SLOT)

/**
 * The icon pack file. All little-endian: a 16-byte header ("WPIC", version 1, count, size 48, format 1 = RGB565,
 * 4 zero bytes), then per icon a 40-byte index entry (fnv1a32 of the id, the offset of its pixels from the file's
 * start, the name's length and 31 bytes of UTF-8 name) sorted by hash, then each icon's 48 x 48 RGB565 pixels.
 */
object IconPack {
    const val SIZE = 48
    const val MAX_ICONS = 128
    /** Name bytes on the watch. */
    const val NAME_MAX = 31
    /** Id bytes the stub keeps; it skips longer ones. */
    const val ID_MAX = 62
    const val PIXEL_BYTES = SIZE * SIZE * 2
    internal val MAGIC = "WPIC".toByteArray()
    private const val HEADER_SIZE = 16
    private const val ENTRY_SIZE = 40

    /** [pixels]: [SIZE] x [SIZE] RGB565, little-endian, row by row. */
    class Icon(val id: String, val name: String, val pixels: ByteArray)

    sealed class Failure(message: String) : Exception(message) {
        data object Empty : Failure("no icons")
        data class TooMany(val count: Int) : Failure("$count icons, at most $MAX_ICONS")
        /** An icon whose pixels aren't [PIXEL_BYTES] long. */
        data class BadPixels(val id: String) : Failure("an icon of the wrong size")
        /** Two ids with the same fnv1a32: the watch couldn't tell them apart. */
        data class Collision(val first: String, val second: String) : Failure("two apps with the same icon hash")
    }

    /** FNV-1a, 32 bits, over the id's UTF-8 bytes. */
    fun fnv1a32(bytes: ByteArray): Long =
        bytes.fold(0x811C9DC5L) { h, b -> ((h xor (b.toLong() and 0xFF)) * 0x01000193L) and 0xFFFFFFFFL }

    fun fnv1a32(id: String): Long = fnv1a32(id.toByteArray(Charsets.UTF_8))

    /** The name's UTF-8 cut to at most [max] bytes, never inside a character. */
    fun trimmed(name: String, max: Int = NAME_MAX): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        var at = 0
        while (at < name.length) {
            val end = name.offsetByCodePoints(at, 1)
            val bytes = name.substring(at, end).toByteArray(Charsets.UTF_8)
            if (out.size() + bytes.size > max) break
            out.write(bytes)
            at = end
        }
        return out.toByteArray()
    }

    /** One pixel as RGB565, each channel rounded to its nearest step. */
    fun rgb565(r: Int, g: Int, b: Int): Int =
        ((r * 31 + 127) / 255 shl 11) or ((g * 63 + 127) / 255 shl 5) or ((b * 31 + 127) / 255)

    /** ARGB colors (straight alpha, row by row, as Bitmap.getPixels gives them) as opaque RGB565 over black. */
    fun pixels(argb: IntArray): ByteArray {
        val out = ByteArray(argb.size * 2)
        argb.forEachIndexed { i, c ->
            val a = c ushr 24
            fun over(v: Int) = (v * a + 127) / 255
            val p = rgb565(over(c shr 16 and 0xFF), over(c shr 8 and 0xFF), over(c and 0xFF))
            out[2 * i] = p.toByte()
            out[2 * i + 1] = (p shr 8).toByte()
        }
        return out
    }

    /** The pack file: at most 128 icons, sorted by the hash of their ids. */
    fun build(icons: List<Icon>): ByteArray {
        if (icons.isEmpty()) throw Failure.Empty
        if (icons.size > MAX_ICONS) throw Failure.TooMany(icons.size)
        icons.firstOrNull { it.pixels.size != PIXEL_BYTES }?.let { throw Failure.BadPixels(it.id) }
        val sorted = icons.map { fnv1a32(it.id) to it }.sortedBy { it.first }
        sorted.zipWithNext().firstOrNull { (a, b) -> a.first == b.first }?.let { (a, b) -> throw Failure.Collision(a.second.id, b.second.id) }
        val firstPixels = HEADER_SIZE + ENTRY_SIZE * icons.size
        return buf {
            add(MAGIC); le16(1); le16(icons.size); le16(SIZE); le16(1); le32(0)
            sorted.forEachIndexed { index, (hash, icon) ->
                val name = trimmed(icon.name)
                le32(hash); le32((firstPixels + index * PIXEL_BYTES).toLong()); u8(name.size)
                add(name); add(ByteArray(NAME_MAX - name.size))
            }
            sorted.forEach { add(it.second.pixels) }
        }
    }
}

package tools.fmc.companion.wire

// Installing an app package from the phone over K (src/wp2apps/install.py): INFO, BEGIN, DATA…, END.
// Port of ios/WireKit Install.swift.

const val LOADER_SLOT = 0xFF

/** The first Watch 3 Pro stub that takes app slots 24..127 (cmf-watch-sdk docs/abi-1.4.md, "128 app slots"). */
const val SLOTS_128_STUB = 71L

/** App slots on the watch, 0..n-1: 8 before stub 8, 16 from it, 24 from stub 29 on a Watch Pro 2 and stub 26 on a
 *  Watch 3 Pro, 128 from stub 71 on a Watch 3 Pro (cmf-watch-sdk src/wp2apps/install.py `slots`). */
fun appSlots(stub: Long, model: Int): Int = when {
    model == MODEL_WP3 && stub >= SLOTS_128_STUB -> 128
    stub >= (if (model == MODEL_WP3) 26 else 29) -> 24
    stub >= 8 -> 16
    else -> 8
}

/** The stub's release from INFO on 0xFE; 1 when the reply doesn't say. */
suspend fun stubVersion(s: Requester): Long = stubInfo(s).version

internal suspend fun stubInfo(s: Requester): Stub = parseStubReply(s.call(Cmd.INFO, bytes(STUB_SLOT))) ?: Stub(1, null)

/** Package header byte 0x38: the model a loader is built for (0 Watch Pro 2, 2 Watch 3 Pro); 0 for every app. */
private const val LOADER_MODEL_OFFSET = 0x38
private fun loaderModel(stubModel: Int) = if (stubModel == MODEL_WP3) 2 else 0
private const val HEADER_SIZE = 64
private const val DATA_MAX = 128

/** `crc`: CRC-32 of the image, tells two builds with the same version apart. */
data class PackageHeader(val kind: Int, val name: String, val version: Long, val crc: Long = 0)

sealed class InstallError(message: String) : Exception(message) {
    data object Busy : InstallError("the app is running on the watch")
    /** Every one of the watch's [slots] app slots holds another app. */
    data class NoFreeSlot(val slots: Int) : InstallError("all $slots app slots on the watch are taken")
    data object NotAPackage : InstallError("not an app package")
    data class Refused(val status: Int) : InstallError("refused (%02X)".format(status))
    /** A loader built for the other watch model (header byte 0x38). */
    data object WrongModel : InstallError("this App Loader is for another watch model")
    /** A figOS app (kind 3) for a watch without figOS. */
    data object NeedsFigos : InstallError("this app needs the figOS firmware")
    /** A native app or loader for a watch that runs figOS: it takes figOS apps only. */
    data object FigosOnly : InstallError("this watch runs figOS, which takes figOS apps only")
    /** A figOS app over [FIGOS_IMAGE_MAX]. */
    data object TooBig : InstallError("the app is over 128 KB")
}

/** The first stub that takes a package's widget icon trailer ("WP2W", cmf-watch-sdk docs/app-icons.md). */
private const val TRAILER_STUB = 10

/** The package without its widget icon trailer, the same bytes as one packed without icons: body_crc doesn't cover
 *  the trailer (package.strip_trailer). An older stub refuses any byte past what the header says. */
internal fun stripTrailer(p: ByteArray): ByteArray {
    if (p.size < HEADER_SIZE) return p
    val end = HEADER_SIZE + p.le32(36) + 4 * p.le32(44)
    return if (end < p.size) p.copyOf(end.toInt()) else p
}

/** The package header (`package.HEADER`: magic "WP2A", abi, kind, abi_minor, name[24], version, size, entry,
 * relocations, crc, …). */
fun parseHeader(d: ByteArray): PackageHeader? {
    if (d.size < HEADER_SIZE || !d.copyOf(4).contentEquals("WP2A".toByteArray())) return null
    val name = d.copyOfRange(8, 32).takeWhile { it != 0.toByte() }.toByteArray()
    return PackageHeader(d.u8(6), String(name), d.le32(32), d.le32(48))
}

/** The store `device`s an app package runs on (cmf-watch-sdk docs/abi-1.4.md, "Watch models"): byte 5 of its "WP2F"
 * record, after the 96×96 icon or at the image's start; bit 0 Watch Pro 2, bit 1 Watch 3 Pro, 0 or no record = every
 * watch. */
fun packageDevices(d: ByteArray): List<String> {
    fun magic(at: Int, m: String) = d.size >= at + 4 && d.copyOfRange(at, at + 4).contentEquals(m.toByteArray())
    val at = HEADER_SIZE + if (magic(HEADER_SIZE, "WP2I")) 16 + 96 * 96 * 3 else 0
    val bits = if (d.size >= at + 6 && magic(at, "WP2F")) d.u8(at + 5) else 0
    return listOf(1 to "watch_pro_2", 2 to "watch_3_pro").filter { bits == 0 || bits and it.first != 0 }.map { it.second }
}

internal fun check(r: ByteArray): ByteArray {
    if (r.isEmpty()) throw InstallError.Refused(0xFF)
    if (r.u8(0) == Status.BUSY.code) throw InstallError.Busy
    if (r.u8(0) != Status.OK.code) throw InstallError.Refused(r.u8(0))
    return r.copyOfRange(1, r.size)
}

/** Headers of the occupied slots (0 until [slots] and the loader). */
suspend fun installed(s: Requester, slots: Int): Map<Int, PackageHeader> {
    val out = sortedMapOf<Int, PackageHeader>()
    for (slot in (0 until slots) + LOADER_SLOT) {
        parseHeader(check(s.call(Cmd.INFO, bytes(slot))))?.let { out[slot] = it }
    }
    return out
}

/**
 * Installs an app package into the slot of the same name, else the first free one, a loader package (kind 1)
 * into slot L, and a figOS app (kind 3) into slot 0xFB; returns the slot. `Busy` while that app (or the loader's menu)
 * runs on the watch. An app's widget icon trailer goes to stub 10 as it is (the stub checks it and drops a broken one);
 * an older stub gets the package without it. A figOS app's END only says the stub kept it: figOS's own outcome comes
 * on the console ([figosInstalled]).
 */
suspend fun install(s: Requester, pkg: ByteArray, progress: (Double) -> Unit): Int {
    val header = parseHeader(pkg)?.takeIf { it.kind == 0 || it.kind == 1 || it.kind == KIND_WASM } ?: throw InstallError.NotAPackage
    var file = pkg
    val info = stubInfo(s)
    val figos = isFigos(s)
    if (figos != (header.kind == KIND_WASM)) throw if (figos) InstallError.FigosOnly else InstallError.NeedsFigos
    val slot = if (figos) {
        if (pkg.le32(36) > FIGOS_IMAGE_MAX) throw InstallError.TooBig
        FIGOS_SLOT
    } else if (header.kind == 1) {
        if (pkg.u8(LOADER_MODEL_OFFSET) != loaderModel(info.model)) throw InstallError.WrongModel
        LOADER_SLOT
    } else {
        val stub = info.version
        if (stub < TRAILER_STUB) file = stripTrailer(pkg)
        val slots = appSlots(stub, info.model)
        val used = installed(s, slots)
        used.entries.firstOrNull { it.key < slots && it.value.name == header.name }?.key
            ?: (0 until slots).firstOrNull { it !in used }
            ?: throw InstallError.NoFreeSlot(slots)
    }
    send(s, file, slot, info.model, progress)
    return slot
}

/** BEGIN, DATA… and END of one file into [slot]: an app package, or another file the stub keeps in a slot of its own. */
internal suspend fun send(s: Requester, file: ByteArray, slot: Int, model: Int, progress: (Double) -> Unit) {
    check(s.call(Cmd.BEGIN, buf { u8(slot); le32(file.size.toLong()); le32(crc32(file)) }))
    for (off in file.indices step DATA_MAX) {
        val end = minOf(off + DATA_MAX, file.size)
        val r = check(s.call(if (model == MODEL_WP3) Cmd.DATA_WP3 else Cmd.DATA, buf { le32(off.toLong()); add(file.copyOfRange(off, end)) }))
        if (r.size != 4 || r.le32(0) != end.toLong()) throw InstallError.Refused(0xFE)
        progress(end.toDouble() / file.size)
    }
    check(s.call(Cmd.END, bytes(0)))
}

/** Removes the app in [slot] with its data (stub DELETE). [InstallError.Busy] while that app runs on the watch. */
suspend fun remove(s: Requester, slot: Int) {
    check(s.call(Cmd.DELETE, bytes(slot)))
}

// Apps menu order (cmf-watch-sdk docs/app-order.md)

/** No single WP2ORDER table in the image (a loader older than the app order), more names than it has
 *  fields ([orderCapacity]), or a name not 1..23 UTF-8 bytes. */
class OrderError(message: String) : Exception(message)

private fun ByteArray.has(magic: ByteArray, at: Int) = at + magic.size <= size && magic.indices.all { this[at + it] == magic[it] }

/** Where the magic of each WP2ORDER table in the package starts; one in a loader that takes an order. */
private fun orderTables(pkg: ByteArray): List<Int> {
    val magic = "WP2ORDER".toByteArray()
    return (HEADER_SIZE..pkg.size - magic.size).filter { pkg.has(magic, it) }
}

/** Fields of the table at [t]: 128 or 24 when `ORDEREND` follows that many, else 16 (cmf-watch-sdk docs/app-order.md). */
private fun orderFields(pkg: ByteArray, t: Int): Int {
    val end = "ORDEREND".toByteArray()
    return when {
        pkg.has(end, t + 128 * 24) -> 128
        pkg.has(end, t + 24 * 24) -> 24
        else -> 16
    }
}

/** How many names the loader package's order table takes: 128 in a Watch 3 Pro loader for 128 app slots, 24 in a
 *  loader for 24, else 16. */
fun orderCapacity(pkg: ByteArray): Int = orderTables(pkg).firstOrNull()?.let { orderFields(pkg, it + 8) } ?: 16

/**
 * The loader package with the Apps menu order [names] (package names, first row first) in its WP2ORDER table,
 * re-signed: the image CRC at 0x30, then the header CRC at 0x34. Install it to slot 0xFF like any loader.
 */
fun setOrder(pkg: ByteArray, names: List<String>): ByteArray {
    val hits = orderTables(pkg)
    if (hits.size != 1) throw OrderError("no WP2ORDER table in the loader")
    val t = hits[0] + 8
    val fields = orderFields(pkg, t)
    val field = 24
    if (t + fields * field > pkg.size) throw OrderError("no WP2ORDER table in the loader")
    val encoded = names.map { it.toByteArray() }
    if (encoded.size > fields || encoded.any { it.size !in 1..23 }) throw OrderError("at most $fields names of 1..23 bytes")
    val p = pkg.copyOf()
    ByteArray(fields * field).also { table -> encoded.forEachIndexed { i, n -> n.copyInto(table, i * field) } }.copyInto(p, t)
    fun put(v: Long, at: Int) { for (k in 0..3) p[at + k] = (v shr (8 * k)).toByte() }
    put(crc32(p.copyOfRange(HEADER_SIZE, p.size)), 0x30)
    put(crc32(p.copyOfRange(0, 0x34)), 0x34)
    return p
}

/** The phone keeps the settings page. Only [watch] goes to the watch, widget icons and all. */
data class AppBundle(val watch: ByteArray, val html: String? = null)

fun appBundle(data: ByteArray): AppBundle {
    val header = parseHeader(data) ?: throw InstallError.NotAPackage
    val plain = AppBundle(data)
    if (!data.copyOfRange(data.size - 4, data.size).contentEquals("FMC1".toByteArray())) return plain
    val body = HEADER_SIZE + data.le32(36) + 4 * data.le32(44)
    // The last four bytes of an image or an icon may themselves spell FMC1.
    if (body == data.size.toLong()) return plain
    if (body > data.size || header.kind != 0 || header.name.isBlank()) throw InstallError.NotAPackage
    val start = body.toInt()
    val icons = if (data.size - start >= 12 && data.decodeToString(start, start + 4) == "WP2W" &&
        data.u8(start + 4) == 1 && data.u8(start + 5) in 1..16 && data.le16(start + 6) == 40)
        12 + 4800 * data.u8(start + 5) else 0
    if (start + icons == data.size) return plain
    val length = data.le32(data.size - 8)
    if (length !in 1L..262144) throw InstallError.NotAPackage
    val end = data.size - 8 - length.toInt()
    if (end != start && end != start + icons) throw InstallError.NotAPackage
    val html = try {
        data.decodeToString(end, data.size - 8, throwOnInvalidSequence = true)
    } catch (_: java.nio.charset.CharacterCodingException) { throw InstallError.NotAPackage }
    return AppBundle(data.copyOf(end), html)
}

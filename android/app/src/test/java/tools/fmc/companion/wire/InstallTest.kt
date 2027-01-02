package tools.fmc.companion.wire

import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** The stub's install commands, scripted: `used` slots answer INFO with a header, writes are recorded. */
class FakeInstaller : Requester {
    val used = mutableMapOf<Int, ByteArray>()
    val calls = mutableListOf<Pair<Int, ByteArray>>()
    var beginStatus = Status.OK
    /** INFO 0xFE: a stub 1 answers it as a bad slot. */
    var stub = bytes(1)

    override suspend fun call(c2: Int, payload: ByteArray, timeoutMs: Long): ByteArray {
        calls += c2 to payload
        return when (c2) {
            Cmd.INFO -> if (payload.u8(0) == STUB_SLOT) stub else bytes(0) + (used[payload.u8(0)] ?: ByteArray(0))
            Cmd.BEGIN -> bytes(beginStatus.code)
            Cmd.DATA, Cmd.DATA_WP3 -> buf { u8(0); le32(payload.le32(0) + payload.size - 4) }
            else -> bytes(0)
        }
    }
}

fun namedHeader(c: Char) = Vectors.header.also { it[8] = c.code.toByte() }

class InstallTest {
    private val pkg = Vectors.pkg
    private val pkgHex get() = hex(pkg.getString("hex"))

    @Test fun settingsStayOnThePhone() {
        val page = "<p>試</p>"
        fun bundle(watch: ByteArray, html: ByteArray, length: Long = html.size.toLong()) =
            watch + html + buf { le32(length) } + "FMC1".toByteArray()
        val icons = "WP2W".toByteArray() + bytes(1, 1, 40, 0) + ByteArray(4 + 4800)
        for (watch in listOf(pkgHex, pkgHex + icons)) {
            assertNull(appBundle(watch).html)
            val result = appBundle(bundle(watch, page.toByteArray()))
            assertContentEquals(watch, result.watch)
            assertEquals(page, result.html)
        }
        val incidental = pkgHex + icons.dropLast(4).toByteArray() + "FMC1".toByteArray()
        assertContentEquals(incidental, appBundle(incidental).watch)
        assertEquals(262144, appBundle(bundle(pkgHex, ByteArray(262144) { 65 })).html?.length)
        for (bad in listOf(bundle(pkgHex, bytes()), bundle(pkgHex, bytes(255)), bundle(pkgHex, ByteArray(262145)),
            bundle(pkgHex, bytes(65), 2), bundle(pkgHex, bytes(65), 0xffffffff), bundle(pkgHex + icons, bytes(65), 4),
            bundle(pkgHex.copyOf().apply { this[6] = KIND_WASM.toByte() }, bytes(65)),
            bundle(pkgHex.copyOf().apply { this[6] = 1 }, bytes(65)))) {
            assertFailsWith<InstallError.NotAPackage> { appBundle(bad) }
        }
    }

    @Test fun headerMatchesPython() {
        assertEquals(Vectors.pkgHeader, parseHeader(Vectors.header))
        assertEquals(Vectors.pkgHeader, parseHeader(pkgHex))
        assertNull(parseHeader(ByteArray(64)))
    }

    @Test fun payloadsMatchPython() = runBlocking {
        val f = FakeInstaller()
        f.used += mapOf(0 to namedHeader('x'), 1 to namedHeader('y'), 2 to namedHeader('z'))
        val seen = mutableListOf<Double>()
        assertEquals(3, install(f, pkgHex) { seen += it })
        val writes = f.calls.filter { it.first != Cmd.INFO }.map { it.second.hex() }
        val data = pkg.getJSONArray("data_hex").let { a -> List(a.length()) { a.getString(it) } }
        assertEquals(listOf(pkg.getString("begin_hex")) + data + pkg.getString("end_hex"), writes)
        assertEquals(1.0, seen.last())
    }

    @Test fun picksSameNameSlot() = runBlocking {
        val f = FakeInstaller().apply { used[5] = Vectors.header }
        assertEquals(5, install(f, pkgHex) {})
    }

    @Test fun installBusy() = runBlocking {
        val f = FakeInstaller().apply { beginStatus = Status.BUSY }
        assertFailsWith<InstallError.Busy> { install(f, pkgHex) {} }
        assertTrue(f.calls.none { it.first == Cmd.DATA }, "nothing half-written")
    }

    @Test fun noFreeSlot() = runBlocking {
        val f = FakeInstaller()
        for (i in 0 until 8) f.used[i] = namedHeader('a' + i)
        assertEquals(8, assertFailsWith<InstallError.NoFreeSlot> { install(f, pkgHex) {} }.slots)
        assertTrue(f.calls.none { it.first == Cmd.INFO && it.second.u8(0) == 8 }, "stub 1: slots 0..7 only")
    }

    @Test fun stubEightHasSixteenSlots() = runBlocking {
        assertEquals(listOf(8, 8, 16, 16, 24), listOf(1L, 7L, 8L, 28L, 29L).map { appSlots(it, MODEL_WP2) })
        assertEquals(listOf(8, 16, 16, 24, 24, 128, 128), listOf(7L, 8L, 25L, 26L, 70L, 71L, 72L).map { appSlots(it, MODEL_WP3) })
        assertEquals(listOf(24, 24, 24), listOf(70L, 71L, 72L).map { appSlots(it, MODEL_WP2) })
        val f = FakeInstaller().apply { stub = bytes(0, 8, 0, 0, 0, 4) }
        for (i in 0 until 8) f.used[i] = namedHeader('a' + i)
        assertEquals(8, install(f, pkgHex) {}, "the first free slot past 7")
        for (i in 8 until 16) f.used[i] = namedHeader('a' + i)
        assertEquals(16, assertFailsWith<InstallError.NoFreeSlot> { install(f, pkgHex) {} }.slots)
    }

    @Test fun stubTwentyNineHasTwentyFourSlots() = runBlocking {
        val f = FakeInstaller().apply { stub = bytes(0, 29, 0, 0, 0, 4) }
        for (i in 0 until 16) f.used[i] = namedHeader('A' + i)
        assertEquals(16, install(f, pkgHex) {}, "the first free slot past 15")
        for (i in 16 until 24) f.used[i] = namedHeader('A' + i)
        assertEquals(24, assertFailsWith<InstallError.NoFreeSlot> { install(f, pkgHex) {} }.slots)
    }

    /** order-vectors.json: tools/order-vectors.py, from the SDK's own package.set_order. */
    @Test fun orderMatchesSdk() {
        val o = org.json.JSONObject(java.io.File(System.getProperty("vectors"), "order-vectors.json").readText())
        fun names(a: org.json.JSONArray) = List(a.length()) { a.getString(it) }
        val ok = o.getJSONArray("ok")
        for (i in 0 until ok.length()) {
            val c = ok.getJSONObject(i)
            assertEquals(c.getString("hex"), setOrder(hex(c.getString("loader")), names(c.getJSONArray("names"))).hex())
        }
        val bad = o.getJSONArray("bad")
        for (i in 0 until bad.length()) {
            val c = bad.getJSONObject(i)
            assertFailsWith<OrderError>(c.getString("note")) { setOrder(hex(c.getString("loader")), names(c.getJSONArray("names"))) }
        }
    }

    /** push-vectors.json: tools/push-vectors.py, the records from the SDK's own widget_record and columns_record. */
    @Test fun pushMatchesSdk() {
        val p = Vectors.push
        fun objs(k: String) = p.getJSONArray(k).let { a -> (0 until a.length()).map(a::getJSONObject) }
        fun recs(o: org.json.JSONObject) = o.getJSONArray("records").let { a -> (0 until a.length()).map { hex(a.getString(it)) } }
        assertEquals(Cmd.PUSH, p.getInt("command"))
        objs("widget").forEach { assertEquals(it.getString("hex"), widgetRecord(it.getString("title"), it.getString("value")).hex()) }
        objs("payload").forEach { assertEquals(it.getString("hex"), pushPayload(it.getInt("slot"), it.getInt("kind"), hex(it.getString("data"))).hex()) }
        objs("replies").forEach {
            val want = when {
                it.optBoolean("ok") -> PushResult.Ok
                it.has("later_ms") -> PushResult.Later(it.getLong("later_ms"))
                else -> PushResult.Refused(it.getInt("refused"))
            }
            assertEquals(want, parsePushReply(hex(it.getString("hex"))), it.toString())
        }
        objs("blob").forEach { assertEquals(if (it.isNull("blob")) null else it.getString("blob"), jobBlob(recs(it))?.hex()) }
        objs("http_widget").forEach {
            val want = if (it.optBoolean("none")) null else widgetRecord(it.getString("title"), it.getString("value")).hex()
            assertEquals(want, jobWidget(recs(it))?.hex(), it.toString())
        }
        assertEquals(listOf(false, false, true), listOf(6L, 7L, 8L).map(::canPush))
    }

    @Test fun columnsMatchSdk() {
        fun columns(a: org.json.JSONArray) = (0 until a.length()).map(a::getJSONObject)
            .map { WidgetColumn(it.getString("caption"), if (it.isNull("icon")) null else it.getInt("icon"), it.getString("value")) }
        val ok = Vectors.push.getJSONArray("columns")
        for (i in 0 until ok.length()) ok.getJSONObject(i).let {
            assertEquals(it.getString("hex"), columnsRecord(columns(it.getJSONArray("columns")))?.hex(), it.getString("note"))
        }
        val bad = Vectors.push.getJSONArray("columns_bad")
        for (i in 0 until bad.length()) assertNull(columnsRecord(columns(bad.getJSONArray(i))))
        val first = Vectors.push.getLong("columns_stub")
        assertEquals(listOf(false, true), listOf(first - 1, first).map(::canPushColumns))
        assertEquals(10L, first)
        assertFalse(canPushColumns(9), "stub 9, the face guard, refuses v2")
    }

    /** What the watch receives for [file] from a phone that sees [stub]; BEGIN's size and CRC must be of those bytes. */
    private suspend fun sent(file: ByteArray, stub: Long): String {
        val f = FakeInstaller()
        if (stub > 1) f.stub = buf { u8(0); le32(stub); u8(4) }
        var seen = 0.0
        install(f, file) { seen = it }
        val got = f.calls.filter { it.first == Cmd.DATA }.fold(ByteArray(0)) { a, c -> a + c.second.copyOfRange(4, c.second.size) }
        val begin = f.calls.first { it.first == Cmd.BEGIN }.second
        assertEquals(listOf(got.size.toLong(), crc32(got)), listOf(begin.le32(1), begin.le32(5)))
        assertEquals(1.0, seen)
        return got.hex()
    }

    @Test fun widgetIconTrailer() = runBlocking {
        val t = Vectors.push.getJSONObject("trailer")
        val packed = hex(t.getString("package"))
        val plain = t.getString("plain")
        val ten = t.getLong("stub")
        assertEquals(10L, ten, "stub 9, the face guard, refuses extra bytes at END")
        assertEquals(parseHeader(hex(plain)), parseHeader(packed))
        assertEquals("weather", parseHeader(packed)?.name)
        for (stub in listOf(1L, 7L, 9L, ten - 1)) assertEquals(plain, sent(packed, stub), "stub $stub: the package without icons, byte for byte")
        for (stub in listOf(ten, ten + 1)) assertEquals(packed.hex(), sent(packed, stub), "stub $stub: whole")
        for (stub in listOf(1L, ten)) assertEquals(plain, sent(hex(plain), stub), "no trailer: as it is")
        val damaged = t.getJSONArray("damaged")
        for (i in 0 until damaged.length()) damaged.getJSONObject(i).let { d ->
            val bad = packed.copyOf(d.optInt("keep", packed.size))
            if (d.has("flip")) d.getInt("flip").let { at -> bad[at] = (bad.u8(at) xor 0xFF).toByte() }
            assertEquals(plain, sent(bad, ten - 1), "${d.getString("note")}: an older stub never sees it")
            assertEquals(bad.hex(), sent(bad, ten), "${d.getString("note")}: stub 10 checks it itself")
        }
        val huge = packed.copyOf().also { it.fill(0xFF.toByte(), 44, 48) }
        assertContentEquals(huge, stripTrailer(huge), "a size past the file is left for the stub to refuse")
    }

    @Test fun bytesHelpers() {
        assertContentEquals(bytes(1, 0, 0, 0x80), buf { le32(0x8000_0001L) })
        assertEquals(0x8000_0001L, bytes(1, 0, 0, 0x80).le32(0))
    }

    /** The vector's package as a loader (kind 1) with [model] at header byte 0x38. */
    private fun loaderPackage(model: Int) = pkgHex.also { it[6] = 1; it[0x38] = model.toByte() }

    @Test fun watch3ProStubTakesDataOn90A9() = runBlocking {
        val f = FakeInstaller().apply { stub = bytes(0, 10, 0, 0, 0, 3, MODEL_WP3) }
        assertEquals(0, install(f, pkgHex) {})
        assertTrue(f.calls.any { it.first == Cmd.DATA_WP3 })
        assertFalse(f.calls.any { it.first == Cmd.DATA })
    }

    @Test fun loaderGoesOnlyToItsModel() = runBlocking {
        val wp3 = bytes(0, 10, 0, 0, 0, 3, MODEL_WP3)
        assertEquals(LOADER_SLOT, install(FakeInstaller(), loaderPackage(0)) {})
        assertEquals(LOADER_SLOT, install(FakeInstaller().apply { stub = wp3 }, loaderPackage(2)) {})
        for ((f, model) in listOf(FakeInstaller() to 2, FakeInstaller().apply { stub = wp3 } to 0)) {
            assertFailsWith<InstallError.WrongModel> { install(f, loaderPackage(model)) {} }
            assertFalse(f.calls.any { it.first == Cmd.BEGIN }, "nothing sent")
        }
    }
}

/** cmf-watch-sdk docs/abi-1.4.md, "Watch models": the models byte of the app_features record. */
class PackageDevicesTest {
    @Test fun readsTheModelsByte() {
        val header = ByteArray(64)
        val all = listOf("watch_pro_2", "watch_3_pro")
        assertEquals(all, packageDevices(header + ByteArray(16))) // no record
        assertEquals(all, packageDevices(header + "WP2F".toByteArray() + bytes(1, 0, 0, 0))) // a widget, no models
        assertEquals(listOf("watch_3_pro"), packageDevices(header + "WP2F".toByteArray() + bytes(0, 2, 0, 0)))
        val icon = "WP2I".toByteArray() + ByteArray(12 + 96 * 96 * 3)
        assertEquals(listOf("watch_pro_2"), packageDevices(header + icon + "WP2F".toByteArray() + bytes(0, 1, 0, 0)))
        assertEquals(all, packageDevices(header + icon))
    }
}

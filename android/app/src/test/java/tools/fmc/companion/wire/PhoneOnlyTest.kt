package tools.fmc.companion.wire

import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Phone-only values (docs/miniapp-rpc.md, "Phone-only values"): the `phone_only` vectors of rpc-vectors.json, as iOS
 *  PhoneOnlyTests reads them. */
class PhoneOnlyTest {
    private val v by lazy {
        JSONObject(java.io.File(System.getProperty("vectors"), "rpc-vectors.json").readText()).getJSONObject("phone_only")
    }
    private val storage by lazy { v.getJSONObject("storage").let { o -> o.keys().asSequence().associateWith { o.getString(it) } } }
    private fun list(o: JSONObject, k: String) = if (o.isNull(k)) null else o.getJSONArray(k).let { a -> (0 until a.length()).map(a::getString) }
    private fun each(name: String, f: (JSONObject) -> Unit) = v.getJSONArray(name).let { a -> (0 until a.length()).forEach { f(a.getJSONObject(it)) } }

    @Test fun requestsFillOnThePhone() = each("requests") { c ->
        val note = c.getString("note")
        val r = parseRequest(hex(c.getJSONArray("messages").getString(0)))!!
        val sent = if (r.method == Method.HTTP) Triple("GET", r.args, ByteArray(0)) else splitHttpCall(r.args.copyOfRange(2, r.args.size))
        val got = sent?.let { s -> runCatching { phoneOnlyCall(s.first, s.second, s.third) { storage[it]?.toByteArray() } }.getOrNull() }
        if (c.optBoolean("bad")) {
            assertNull(got, note)
        } else {
            val q = c.getJSONObject("request")
            val url = q.getString("url")
            assertEquals(HttpCall(q.getString("method"), url, httpHost(url.toByteArray(), 4096)!!, hex(q.getString("body"))), got?.call, note)
            assertEquals(list(c, "keep"), got?.keep, note)
        }
    }

    @Test fun repliesKeepOnlyTheirFields() = each("keep") { c ->
        assertEquals(c.getString("out"), String(keepFields(c.getString("body").toByteArray(), list(c, "keep")!!)), c.getString("note"))
    }

    @Test fun valuesNeverGoBack() = each("scrub") { c ->
        val values = c.getJSONObject("values").let { o -> o.keys().asSequence().associateWith { o.getString(it).toByteArray() } }
        val p = PhoneOnlyCall(HttpCall("GET", "https://a.b", "a.b"), null, values)
        assertEquals(c.getString("out"), String(p.reply(c.getString("body").toByteArray())), c.getString("note"))
    }

    private class Fake : Phone {
        val asked = mutableListOf<String>()
        val grants = mutableMapOf<String, Boolean>()
        val https = mutableListOf<Pair<HttpCall, Int>>()
        var reply = "ok".toByteArray()
        override val state = RpcState(KeyValueStore(kotlin.io.path.createTempDirectory("phone-only").toFile()))
        override fun grants(pkg: String) = grants
        override fun osAllows(cap: String) = true
        override fun ask(pkg: String, cap: String, write: Boolean) { asked += "$pkg $cap" }
        override fun saveJob(pkg: String, job: RefreshJob) {}
        override fun deleteJob(pkg: String, id: Int) {}
        override suspend fun call(pkg: String, method: Int, args: ByteArray): List<ByteArray> = emptyList()
        override suspend fun http(pkg: String, c: HttpCall, max: Int): Pair<Int, ByteArray> {
            https += c to max
            if (reply.size > max) throw RpcError(RpcStatus.TOO_LARGE)
            return 200 to reply
        }
        override suspend fun transcribe(pkg: String, wav: ByteArray) = ""
    }

    private fun status(r: List<ByteArray>?) = r!!.first().u8(4)
    private fun call(method: Int, args: ByteArray) = "R1Q".toByteArray() + byteArrayOf(1, method.toByte()) + args

    @Test fun storageIsThePagesAlone() = runBlocking {
        val p = Fake()
        storage.forEach { (k, value) -> p.state.storage.put("app", k, value.toByteArray()) }
        val ws = v.getJSONObject("watch_storage")
        for (k in list(ws, "read")!!) {
            assertEquals(RpcStatus.BAD_REQUEST, status(answer("app", call(Method.STORAGE_GET, k.toByteArray()), p)), "read $k")
            val put = byteArrayOf(0, 1, k.length.toByte()) + k.toByteArray() + byteArrayOf(1)
            assertEquals(RpcStatus.BAD_REQUEST, status(answer("app", call(Method.STORAGE_PUT, put), p)), "write $k")
            assertEquals(RpcStatus.BAD_REQUEST, status(answer("app", call(Method.STORAGE_DELETE, k.toByteArray()), p)), "delete $k")
            assertEquals(storage[k], p.state.storage.get("app", k)?.let { String(it) }, "$k is kept")
        }
        for (k in list(ws, "ok")!!) assertEquals(RpcStatus.OK, status(answer("app", call(Method.STORAGE_GET, k.toByteArray()), p)))
    }

    @Test fun requestRunsCutAndScrubbed() = runBlocking {
        val p = Fake()
        storage.forEach { (k, value) -> p.state.storage.put("app", k, value.toByteArray()) }
        val read = hex(v.getJSONArray("requests").getJSONObject(0).getJSONArray("messages").getString(0))
        assertEquals(RpcStatus.ASK, status(answer("app", read, p)), "the grant is the filled host's")
        assertEquals(listOf("app http:ha.example.net"), p.asked)
        p.grants["http:ha.example.net"] = true
        val effects = (0 until 600).joinToString(",") { "\"effect $it\"" }
        p.reply = """{"entity_id":"light.reading_lamp","state":"on","attributes":{"brightness":128,"friendly_name":"Reading lamp","effect_list":[$effects]}}""".toByteArray()
        assertTrue(p.reply.size > HTTP_BODY_MAX)
        val r = answer("app", read, p)!!
        assertEquals(RpcStatus.OK, status(r))
        assertEquals(KEEP_DOWNLOAD_MAX, p.https.last().second)
        val body = r.drop(1).flatMap { it.copyOfRange(7, it.size).toList() }.toByteArray()
        assertEquals("""{"state":"on","attributes.brightness":128}""", String(body))
        for (m in r) assertTrue("light." !in String(m) && "ha.example" !in String(m))
        p.reply = "ok".toByteArray()
        answer("app", call(Method.HTTP, "\$_ha\$/api/".toByteArray()), p)
        assertEquals(HTTP_BODY_MAX, p.https.last().second, "without a cut, no more than the watch takes")
        assertEquals("https://ha.example.net/api/", p.https.last().first.url)
    }
}

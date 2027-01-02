package tools.fmc.companion.wire

import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener

// Phone-only values (docs/miniapp-rpc.md, "Phone-only values"): settings an app's page keeps on the phone, for what
// must never cross Bluetooth (an address, the ids of things in a home). A storage key that starts with `_` is the
// page's alone: the watch can't read, write or delete it. A watch app names one in a request as `$_key$` and the
// phone puts the value in; `#keep=` at the end of the address cuts the reply to the fields the watch needs, and a
// value put in never goes back to the watch. Port of WireKit PhoneOnly.swift.

/** A storage key only the app's settings page reaches. */
fun isPhoneOnly(key: String) = key.startsWith("_")

/** A storage key the watch may use: [storageKey], and not phone-only. */
fun watchStorageKey(d: ByteArray): String = storageKey(d).also { if (isPhoneOnly(it)) throw RpcError(RpcStatus.BAD_REQUEST) }

/** The most a reply may be before `#keep=` cuts it: a watch request, and a settings page's. */
const val KEEP_DOWNLOAD_MAX = 1 shl 20
const val KEEP_PAGE_DOWNLOAD_MAX = 4 shl 20

private val KEEP_FIELD = Regex("[A-Za-z0-9_.-]{1,64}")

/** The address without its `#keep=` and the fields it names; null keep: none, empty: keep nothing. BAD_REQUEST: more
 *  than 16 fields, or one that isn't 1–64 of `A–Z a–z 0–9 _ - .` without a dot at either end or two in a row. */
fun splitKeep(url: String): Pair<String, List<String>?> {
    val at = url.lastIndexOf("#keep=")
    if (at < 0) return url to null
    val list = url.substring(at + 6)
    if (list.isEmpty()) return url.substring(0, at) to emptyList()
    val fields = list.split(",")
    val ok = fields.size <= 16 && fields.all { KEEP_FIELD.matches(it) && !it.startsWith(".") && !it.endsWith(".") && ".." !in it }
    if (!ok) throw RpcError(RpcStatus.BAD_REQUEST)
    return url.substring(0, at) to fields
}

/** A request with its phone-only values put in: the fields the reply is cut to (null: the whole reply), and each
 *  value put in, by name, taken out of the reply again. */
class PhoneOnlyCall(val call: HttpCall, val keep: List<String>?, val values: Map<String, ByteArray>) {
    /** The longest body to read before the cut. */
    val downloadMax get() = if (keep == null) HTTP_BODY_MAX else KEEP_DOWNLOAD_MAX

    /** The reply as the watch gets it: cut to `keep`, then every value put in replaced by its `$_key$`. */
    fun reply(body: ByteArray): ByteArray {
        var out = keep?.let { keepFields(body, it) } ?: body
        for ((name, value) in values.entries.sortedByDescending { it.value.size }) {
            if (value.size >= 3) out = replacing(out, value, "\$$name\$".toByteArray())
        }
        return out
    }
}

private fun utf8(b: ByteArray): String? =
    runCatching { Charsets.UTF_8.newDecoder().decode(java.nio.ByteBuffer.wrap(b)).toString() }.getOrNull()

/** A watch app's request with each `$_key$` put in from the app's storage (`value`). Only a request whose address
 *  starts with one may name others: then that value is the whole start of the address, a saved `https://host`, and
 *  the rest go only to that host (percent-encoded in the address, as is in the body). BAD_REQUEST: a value that isn't
 *  there, a `$_key$` anywhere else, or an address that isn't https after it. */
fun phoneOnlyCall(method: String, url: ByteArray, body: ByteArray, value: (String) -> ByteArray?): PhoneOnlyCall {
    val bad = RpcError(RpcStatus.BAD_REQUEST)
    val text = utf8(url) ?: throw bad
    val (address, keep) = splitKeep(text)
    val values = mutableMapOf<String, ByteArray>()
    fun take(name: String): String {
        val v = value(name) ?: throw bad
        values[name] = v
        return utf8(v) ?: throw bad
    }
    var filled = address
    var bodyText = if (body.isEmpty()) null else utf8(body)
    val first = mark(filled)
    if (first != null && first.second.first == 0) {
        val start = take(first.first)
        filled = start + fill(filled.substring(first.second.last + 1)) { percentEncode(take(it)) }
        bodyText = bodyText?.let { b -> fill(b) { take(it) } }
    } else if (first != null || bodyText?.let(::mark) != null) {
        throw bad
    }
    val host = httpHost(filled.toByteArray(), max = Int.MAX_VALUE) ?: throw bad
    return PhoneOnlyCall(HttpCall(method, filled, host, bodyText?.toByteArray() ?: body), keep, values)
}

/** Unreserved characters as they are, the rest `%XX`: how a value goes into an address. */
fun percentEncode(v: String) = v.toByteArray().joinToString("") { b ->
    val ch = (b.toInt() and 0xFF).toChar()
    if (ch in 'A'..'Z' || ch in 'a'..'z' || ch in '0'..'9' || ch in "-._~") ch.toString() else "%%%02X".format(b.toInt() and 0xFF)
}

/** The first `$_key$` in `s` whose key is a storage key: its name and where it is. */
private fun mark(s: String): Pair<String, IntRange>? {
    var from = 0
    while (true) {
        val open = s.indexOf("\$_", from)
        if (open < 0) return null
        val close = s.indexOf('$', open + 1)
        if (close > open) {
            val name = s.substring(open + 1, close)
            if (runCatching { storageKey(name.toByteArray()) }.isSuccess) return name to (open..close)
        }
        from = open + 1
    }
}

private fun fill(s: String, value: (String) -> String): String {
    val out = StringBuilder()
    var rest = s
    while (true) {
        val m = mark(rest) ?: break
        out.append(rest, 0, m.second.first).append(value(m.first))
        rest = rest.substring(m.second.last + 1)
    }
    return out.append(rest).toString()
}

/** JSON text of a value, slashes as they are (as WireKit writes it). */
private fun json(v: Any?): String = when (v) {
    null, JSONObject.NULL -> "null"
    is String -> buildString {
        append('"')
        for (c in v) when {
            c == '"' -> append("\\\"")
            c == '\\' -> append("\\\\")
            c == '\n' -> append("\\n")
            c == '\r' -> append("\\r")
            c == '\t' -> append("\\t")
            c < ' ' -> append("\\u%04x".format(c.code))
            else -> append(c)
        }
        append('"')
    }
    is Boolean, is Int, is Long -> v.toString()
    is Number -> v.toDouble().let { d -> if (d == Math.floor(d) && !d.isInfinite() && kotlin.math.abs(d) < 1e15) d.toLong().toString() else d.toString() }
    is JSONObject -> "{" + v.keys().asSequence().joinToString(",") { json(it) + ":" + json(v.get(it)) } + "}"
    is JSONArray -> "[" + (0 until v.length()).joinToString(",") { json(v.get(it)) } + "]"
    else -> json(v.toString())
}

/** A JSON reply cut to `fields` (a dotted name goes into objects): an object becomes a flat object of the fields it
 *  has, in `fields` order, `{"state":"on","attributes.brightness":128}`; an array, an array of those for its objects.
 *  Nothing for an empty list or a reply that isn't JSON. */
fun keepFields(body: ByteArray, fields: List<String>): ByteArray {
    if (fields.isEmpty()) return ByteArray(0)
    val any = runCatching { JSONTokener(utf8(body) ?: return ByteArray(0)).nextValue() }.getOrNull() ?: return ByteArray(0)
    fun lookup(o: JSONObject, path: String): Any? {
        var at: Any? = o
        for (part in path.split(".")) at = (at as? JSONObject)?.let { if (it.has(part)) it.get(part) else null }
        return at
    }
    fun one(o: JSONObject) = "{" + fields.mapNotNull { f -> lookup(o, f)?.let { json(f) + ":" + json(it) } }.joinToString(",") + "}"
    return when (any) {
        is JSONObject -> one(any)
        is JSONArray -> "[" + (0 until any.length()).mapNotNull { (any.get(it) as? JSONObject)?.let(::one) }.joinToString(",") + "]"
        else -> return ByteArray(0)
    }.toByteArray()
}

private fun replacing(d: ByteArray, what: ByteArray, with: ByteArray): ByteArray {
    val out = java.io.ByteArrayOutputStream()
    var i = 0
    while (i < d.size) {
        if (i + what.size <= d.size && (what.indices).all { d[i + it] == what[it] }) {
            out.write(with); i += what.size
        } else {
            out.write(d[i].toInt()); i++
        }
    }
    return out.toByteArray()
}

package tools.fmc.companion

import android.content.Context
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.imePadding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.viewinterop.AndroidView
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONArray
import org.json.JSONObject
import tools.fmc.companion.wire.OAuthRequest
import tools.fmc.companion.wire.RpcError
import tools.fmc.companion.wire.headerHost
import tools.fmc.companion.wire.looksSecret
import tools.fmc.companion.wire.settingValue
import tools.fmc.companion.wire.settingsCall
import tools.fmc.companion.wire.settingsDocument
import tools.fmc.companion.wire.settingsHeader
import tools.fmc.companion.wire.settingsSecret
import tools.fmc.companion.wire.storageKey

/** A watch app's own settings page (docs/apps.md, "Settings pages"). */
@Composable
fun SettingsPageScreen(pkg: String, html: String, back: () -> Unit) {
    var asking by remember { mutableStateOf<Pair<String, CompletableDeferred<Boolean>>?>(null) }
    asking?.let { (host, answer) ->
        val done = { yes: Boolean -> asking = null; answer.complete(yes); Unit }
        AlertDialog(onDismissRequest = { done(false) }, title = { Text(stringResource(R.string.ask_http_write, pkg, host)) },
            confirmButton = { TextButton({ done(true) }) { Text(stringResource(R.string.allow)) } },
            dismissButton = { TextButton({ done(false) }) { Text(stringResource(R.string.dont_allow)) } })
    }
    Column {
        Bar(stringResource(R.string.settings), back)
        AndroidView({ context ->
            // the page's prefers-color-scheme follows the activity's theme (values-night/themes.xml)
            WebView(context).apply {
                @Suppress("SetJavaScriptEnabled")
                settings.javaScriptEnabled = true
                settings.blockNetworkLoads = true
                settings.allowContentAccess = false
                setBackgroundColor(android.graphics.Color.TRANSPARENT)
                // only the document itself: a link or `location = …` could carry the settings out
                webViewClient = object : WebViewClient() {
                    override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = true
                }
                addJavascriptInterface(SettingsBridge(context, pkg, this) { host ->
                    CompletableDeferred<Boolean>().also { asking = host to it }.await()
                }, "fmcNative")
                loadDataWithBaseURL(null, settingsDocument(html), "text/html", "utf-8", null)
            }
        }, Modifier.fillMaxSize().imePadding(), onRelease = { it.destroy() })
    }
}

/** Why the page's call was refused: `invalid`, `token`, `full`, `denied` or `failed`. */
class Refused(why: String) : Exception(why)

/** What the page can do: read and write its own app's settings, set (never read) that app's headers and sign-ins, and
 *  send requests with them to hosts the user allows (`confirm` asks). Refusals reach the page as an Error with
 *  [Refused]'s message. */
class SettingsBridge(private val context: Context, private val pkg: String, private val view: WebView, private val confirm: suspend (String) -> Boolean) {
    private val store = appStorage(context)
    private val grants = Grants(context)
    private val logins = Logins(context)
    private val asking = Mutex()

    /** A JSON array of strings in, `{"value": …}` or `{"error": …}` out. The answer to a call that waits for the user
     *  or the network is "" and comes later, to the page's `fmcDone(id, …)`. */
    @JavascriptInterface
    fun call(id: Int, json: String): String {
        val a = JSONArray(json).let { j -> List(j.length()) { j.getString(it) } }
        if (a.first() != "request" && a.first() != "login") return answer(a) { run(a) }
        // not the screen's scope: a sign-in ends well even when the screen is gone
        CoroutineScope(Dispatchers.Main).launch {
            val r = answer(a) { runLater(a) }
            view.evaluateJavascript("fmcDone($id, $r)", null)
        }
        return ""
    }

    private inline fun answer(a: List<String>, run: () -> Any?): String = runCatching { JSONObject().put("value", run()) }
        .onSuccess { if (a.first() in listOf("set", "setHeader", "setSecret", "login", "logout")) RpcService.changed(context, pkg) }
        .getOrElse { JSONObject().put("error", (it as? Refused)?.message ?: "invalid") }.toString()

    private fun host(text: String) = headerHost(text) ?: throw Refused("invalid")

    private fun run(a: List<String>): Any? = when (a.first() to a.size) {
        "get" to 2 -> store.get(pkg, storageKey(a[1].toByteArray()))?.let { b ->
            // null for the app's own bytes that aren't text, as on iOS
            runCatching { Charsets.UTF_8.newDecoder().decode(java.nio.ByteBuffer.wrap(b)).toString() }.getOrNull()
        }
        "set" to 3 -> {
            val key = storageKey(a[1].toByteArray())
            if (a[2].isEmpty()) store.delete(pkg, key) else {
                if (looksSecret(a[2])) throw Refused("token")
                val value = settingValue(a[2]) ?: throw Refused("invalid")
                try { store.put(pkg, key, value) } catch (_: RpcError) { throw Refused("full") }
            }
            null
        }
        "headers" to 2 -> JSONArray(grants.headers(pkg, host(a[1])).map { it.first }.filter { !it.startsWith("$") } +
            listOfNotNull(logins.get(pkg, host(a[1]))?.let { "Authorization" }))
        "setHeader" to 4 -> {
            grants.setHeader(pkg, host(a[1]), settingsHeader(a[2], a[3]) ?: throw Refused("invalid"))
            null
        }
        "secrets" to 2 -> JSONArray(grants.headers(pkg, host(a[1])).map { it.first }.filter { it.startsWith("$") }.map { it.drop(1) })
        "setSecret" to 4 -> {
            grants.setHeader(pkg, host(a[1]), settingsSecret(a[2], a[3]) ?: throw Refused("invalid"))
            null
        }
        "logout" to 2 -> {
            logins.set(pkg, host(a[1]), null)
            null
        }
        else -> throw Refused("invalid")
    }

    private suspend fun runLater(a: List<String>): Any? = when (a.first() to a.size) {
        "request" to 4 -> {
            val c = settingsCall(a[1], a[2], a[3]) ?: throw Refused("invalid")
            allow(host(c.host))
            val (code, body) = try {
                PhoneServices(context, grants).fetch(pkg, c, 256 shl 10)
            } catch (_: Exception) {
                throw Refused("failed")
            }
            if (body.size > 256 shl 10) throw Refused("failed")
            JSONObject().put("status", code).put("body", String(body))
        }
        "login" to 6 -> {
            val r = OAuthRequest(a[2], a[3], a[4], a[5])
            val host = host(a[1])
            if (!r.valid) throw Refused("invalid")
            allow(host)
            logins.signIn(pkg, host, r)
            null
        }
        else -> throw Refused("invalid")
    }

    /** The user's answer for `host`, asked here when there is none; Don't Allow only says no to this once. */
    private suspend fun allow(host: String) = asking.withLock {
        val answer = grants.of(pkg)["http:$host"] ?: confirm(host).also { if (it) grants.set(pkg, "http:$host", true) }
        if (!answer) throw Refused("denied")
    }
}

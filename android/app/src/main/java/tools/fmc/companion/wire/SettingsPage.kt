package tools.fmc.companion.wire

// An app's settings page (docs/apps.md, "Settings pages"): one HTML file next to the app in fmctools/apps, shown in a
// web view while the user looks at it. It has no network and can't leave its document; `fmc` below is all it reaches.
// Port of WireKit SettingsPage.swift, and of settingValue and looksSecret from its Storage.swift.

/** Where the page of a store app is. Only these reviewed pages can use headers, sign-in and requests. */
// ponytail: straight from GitHub; a file field on the store's record if GitHub ever is a problem
fun settingsPageUrl(slug: String, figos: Boolean = false) =
    "https://raw.githubusercontent.com/fmctools/apps/main/${if (figos) "figos" else "apps"}/$slug/settings.html"

/** The page behind our policy and bridge. They come first: no script of the page runs before them, and a policy the
 *  page adds itself can only narrow this one. */
fun settingsDocument(html: String) = """
<!doctype html><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; form-action 'none'; base-uri 'none'">
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>:root { color-scheme: light dark; font: 17px system-ui }</style>
<script>{
  const open = {};
  let last = 0;
  window.fmcDone = (id, r) => { open[id]?.(r); delete open[id]; };
  const call = (...a) => new Promise((ok, no) => {
    const id = ++last, done = r => r.error ? no(new Error(r.error)) : ok(r.value ?? null);
    open[id] = done;
    const r = fmcNative.call(id, JSON.stringify(a.map(String)));
    if (r) fmcDone(id, JSON.parse(r));
  });
  window.fmc = Object.freeze({
    get: k => call("get", k), set: (k, v) => call("set", k, v ?? ""),
    headers: h => call("headers", h), setHeader: (h, n, v) => call("setHeader", h, n, v ?? ""),
    secrets: h => call("secrets", h), setSecret: (h, n, v) => call("setSecret", h, n, v ?? ""),
    request: (m, u, b) => call("request", m, u, b ?? ""),
    login: (h, o) => call("login", h, o.authorize, o.token, o.client, o.scope ?? ""), logout: h => call("logout", h),
    haptic: kind => call("haptic", kind),
  });
}</script>
""".trim() + "\n" + html

private const val SETTING_MAX = 512

/** A value that is a token rather than a setting: `Bearer …`, or a JSON Web Token. A token belongs in an app's
 *  headers: a setting goes to the watch, over Bluetooth anyone nearby can read. */
fun looksSecret(value: String): Boolean {
    val v = value.trim()
    if (v.startsWith("bearer ", ignoreCase = true)) return true
    val parts = v.split(".")
    return parts.size == 3 && parts[0].startsWith("eyJ") && parts.all { Regex("[A-Za-z0-9_-]+").matches(it) }
}

/** What a page may save: 1–512 bytes of UTF-8, no control characters but line breaks (a list, one item a line), no
 *  token. WireKit's with `lines: true`. */
fun settingValue(text: String): ByteArray? = text.toByteArray().takeIf {
    it.size in 1..SETTING_MAX && text.none { it.isISOControl() && it != '\n' } && !looksSecret(text)
}

/** A host as `http:<host>` caps have it: lowercase, no scheme, port or path. null for anything else. */
fun headerHost(text: String): String? = text.lowercase().takeIf { Regex("[a-z0-9.-]{1,253}").matches(it) }

/** `fmc.request`: a method http.request has, an https address, no body on a GET. null: refused. */
fun settingsCall(method: String, url: String, body: String): HttpCall? {
    val host = httpHost(url.toByteArray(), max = 4096) ?: return null
    return HttpCall(method, url, host, body.toByteArray()).takeIf { method in HttpCall.METHODS && (method != "GET" || body.isEmpty()) }
}

/** A header a page may set: a plain name, and a value of printable ASCII ("" removes the header). null: refused. */
fun settingsHeader(name: String, value: String): Pair<String, String>? = (name to value).takeIf {
    Regex("[A-Za-z0-9_-]{1,64}").matches(name) && value.length <= 4096 && value.all { it in ' '..'~' }
}

/** A secret a page may save: kept with the host's headers as the row `$name`, sent as no header, filled in for
 *  `$name$` (`withSecrets`). The same names and values as `settingsHeader`. null: refused. */
fun settingsSecret(name: String, value: String): Pair<String, String>? = settingsHeader(name, value)?.let { "$" + it.first to it.second }

import Foundation

// An app's settings page (docs/apps.md, "Settings pages"): one HTML file next to the app in fmctools/apps, shown in a
// web view while the user looks at it. It has no network and can't leave its document; `fmc` below is all it reaches.

/// Where the page of a store app is. Reviewed and merged with the app. File imports get a smaller bridge.
/// ponytail: straight from GitHub; a file field on the store's record if GitHub ever is a problem
public func settingsPageURL(_ slug: String, figos: Bool = false) -> URL {
    URL(string: "https://raw.githubusercontent.com/fmctools/apps/main")!.appending(path: figos ? "figos" : "apps").appending(path: slug).appending(path: "settings.html")
}

/// The page behind our policy and bridge. They come first: no script of the page runs before them, and a policy the
/// page adds itself can only narrow this one.
public func settingsDocument(_ html: String) -> String {
    """
    <!doctype html><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; form-action 'none'; base-uri 'none'">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <style>:root { color-scheme: light dark; font: 17px system-ui }</style>
    <script>{
      const call = (...a) => webkit.messageHandlers.fmc.postMessage(a.map(String));
      window.fmc = Object.freeze({
        get: k => call("get", k), set: (k, v) => call("set", k, v ?? ""),
        headers: h => call("headers", h), setHeader: (h, n, v) => call("setHeader", h, n, v ?? ""),
        secrets: h => call("secrets", h), setSecret: (h, n, v) => call("setSecret", h, n, v ?? ""),
        request: (m, u, b) => call("request", m, u, b ?? ""),
        login: (h, o) => call("login", h, o.authorize, o.token, o.client, o.scope ?? ""), logout: h => call("logout", h),
        haptic: kind => call("haptic", kind),
      });
    }</script>
    \(html)
    """
}

/// A host as `http:<host>` caps have it: lowercase, no scheme, port or path. nil for anything else.
public func headerHost(_ text: String) -> String? {
    let h = text.lowercased()
    return (1...253).contains(h.utf8.count) && h.utf8.allSatisfy {
        (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2D || $0 == 0x2E } ? h : nil
}

/// `fmc.request`: a method http.request has, an https address, no body on a GET. nil: refused.
public func settingsCall(_ method: String, _ url: String, _ body: String) -> HTTPCall? {
    guard HTTPCall.methods.contains(method), let u = httpsURL(Data(url.utf8)), method != "GET" || body.isEmpty else { return nil }
    return HTTPCall(method: method, url: u, body: Data(body.utf8))
}

/// A header a page may set: a plain name, and a value of printable ASCII ("" removes the header). nil: refused.
public func settingsHeader(_ name: String, _ value: String) -> HTTPHeader? {
    guard (1...64).contains(name.utf8.count), name.utf8.allSatisfy({
        (0x61...0x7A).contains($0) || (0x41...0x5A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2D || $0 == 0x5F }),
          value.utf8.count <= 4096, value.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
    return HTTPHeader(name: name, value: value)
}

/// Only bytes after the app and its relocations can be a phone page. Leave widget icons on the watch file.
public func splitSettings(_ data: Data) -> (package: Data, page: String?)? {
    guard let header = parseHeader(data) else { return nil }
    let end = headerSize + Int(data.le(UInt32.self, at: 36)) + 4 * Int(data.le(UInt32.self, at: 44))
    guard data.count != end, data.suffix(4) == Data("FMC1".utf8) else { return (data, nil) }
    guard end < data.count, header.kind == 0, !header.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    var boundary = end
    let tail = data.dropFirst(end)
    if tail.count >= 12, tail.starts(with: "WP2W".utf8), tail[tail.startIndex + 4] == 1,
       (1...16).contains(tail[tail.startIndex + 5]), tail.le(UInt16.self, at: 6) == 40 {
        let count = Int(tail[tail.startIndex + 5])
        boundary += 12 + count * 4800
        if boundary == data.count { return (data, nil) }
    }
    let size = Int(data.le(UInt32.self, at: data.count - 8))
    let start = data.count - 8 - size
    guard (1...262144).contains(size), start == end || start == boundary,
          let page = String(data: data.dropFirst(start).prefix(size), encoding: .utf8) else { return nil }
    return (Data(data.prefix(start)), page)
}

/// A secret a page may save: kept with the host's headers as the row `$name`, sent as no header, filled in for
/// `$name$` (`withSecrets`). The same names and values as `settingsHeader`. nil: refused.
public func settingsSecret(_ name: String, _ value: String) -> HTTPHeader? {
    settingsHeader(name, value).map { HTTPHeader(name: "$" + $0.name, value: $0.value) }
}

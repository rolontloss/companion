import Foundation

// Phone-only values (docs/miniapp-rpc.md, "Phone-only values"): settings an app's page keeps on the phone, for what
// must never cross Bluetooth (an address, the ids of things in a home). A storage key that starts with `_` is the
// page's alone: the watch can't read, write or delete it. A watch app names one in a request as `$_key$` and the
// phone puts the value in; `#keep=` at the end of the address cuts the reply to the fields the watch needs, and a
// value put in never goes back to the watch.

/// A storage key only the app's settings page reaches.
public func isPhoneOnly(_ key: String) -> Bool { key.hasPrefix("_") }

/// A storage key the watch may use: `storageKey`, and not phone-only.
public func watchStorageKey(_ d: Data) throws -> String {
    let key = try storageKey(d)
    guard !isPhoneOnly(key) else { throw RPCStatus.badRequest }
    return key
}

/// The most a reply may be before `#keep=` cuts it: a watch request, and a settings page's.
public let keepDownloadMax = 1 << 20, keepPageDownloadMax = 4 << 20

/// The address without its `#keep=` and the fields it names; nil keep: none, [] keep nothing. BAD_REQUEST: more than
/// 16 fields, or one that isn't 1–64 of `A–Z a–z 0–9 _ - .` without a dot at either end or two in a row.
public func splitKeep(_ url: String) throws -> (url: String, keep: [String]?) {
    guard let r = url.range(of: "#keep=", options: .backwards) else { return (url, nil) }
    let list = url[r.upperBound...]
    if list.isEmpty { return (String(url[..<r.lowerBound]), []) }
    let fields = list.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
    let ok = fields.count <= 16 && fields.allSatisfy { f in
        (1...64).contains(f.utf8.count) && !f.hasPrefix(".") && !f.hasSuffix(".") && !f.contains("..")
            && f.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0)
                || [0x2D, 0x2E, 0x5F].contains($0) }
    }
    guard ok else { throw RPCStatus.badRequest }
    return (String(url[..<r.lowerBound]), fields)
}

/// A request with its phone-only values put in.
public struct PhoneOnlyCall: Equatable, Sendable {
    public var call: HTTPCall
    /// The fields the reply is cut to; nil: the whole reply.
    public var keep: [String]?
    /// Each value put in, by name, taken out of the reply again.
    public var values: [String: Data]

    /// The longest body to read before the cut.
    public var downloadMax: Int { keep == nil ? httpBodyMax : keepDownloadMax }

    /// The reply as the watch gets it: cut to `keep`, then every value put in replaced by its `$_key$`.
    public func reply(_ body: Data) -> Data {
        var out = keep.map { keepFields(body, $0) } ?? body
        for (name, value) in values.sorted(by: { $0.value.count > $1.value.count }) where value.count >= 3 {
            out = replacing(out, value, with: Data("$\(name)$".utf8))
        }
        return out
    }
}

/// A watch app's request with each `$_key$` put in from the app's storage (`value`). Only a request whose address
/// starts with one may name others: then that value is the whole start of the address, a saved `https://host`, and
/// the rest go only to that host (percent-encoded in the address, as is in the body). BAD_REQUEST: a value that isn't
/// there, a `$_key$` anywhere else, or an address that isn't https after it.
public func phoneOnlyCall(method: String, url raw: Data, body: Data, value: (String) -> Data?) throws -> PhoneOnlyCall {
    guard let text = String(data: raw, encoding: .utf8) else { throw RPCStatus.badRequest }
    let (address, keep) = try splitKeep(text)
    var values: [String: Data] = [:]
    func take(_ name: String) throws -> String {
        guard let v = value(name), let s = String(data: v, encoding: .utf8) else { throw RPCStatus.badRequest }
        values[name] = v
        return s
    }
    var url = address, bodyText = body.isEmpty ? nil : String(data: body, encoding: .utf8)
    if let first = mark(in: url), first.range.lowerBound == url.startIndex {
        let start = try take(first.name)
        var rest = String(url[first.range.upperBound...])
        rest = try fill(rest) { try take($0).addingPercentEncoding(withAllowedCharacters: unreservedURL) ?? "" }
        url = start + rest
        bodyText = try bodyText.map { b in try fill(b) { try take($0) } }
    } else if mark(in: url) != nil || bodyText.flatMap({ mark(in: $0) }) != nil {
        throw RPCStatus.badRequest
    }
    guard let u = httpsURL(Data(url.utf8)) else { throw RPCStatus.badRequest }
    return PhoneOnlyCall(call: HTTPCall(method: method, url: u, body: bodyText.map { Data($0.utf8) } ?? body),
                         keep: keep, values: values)
}

let unreservedURL = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

/// The first `$_key$` in `s` whose key is a storage key.
private func mark(in s: String) -> (name: String, range: Range<String.Index>)? {
    var from = s.startIndex
    while let open = s.range(of: "$_", range: from..<s.endIndex) {
        let nameStart = s.index(after: open.lowerBound)
        if let close = s.range(of: "$", range: nameStart..<s.endIndex) {
            let name = String(s[nameStart..<close.lowerBound])
            if (try? storageKey(Data(name.utf8))) != nil { return (name, open.lowerBound..<close.upperBound) }
        }
        from = nameStart
    }
    return nil
}

private func fill(_ s: String, _ value: (String) throws -> String) throws -> String {
    var out = "", rest = Substring(s)
    while let m = mark(in: String(rest)) {
        let r = String(rest)
        out += r[..<m.range.lowerBound] + (try value(m.name))
        rest = Substring(r[m.range.upperBound...])
    }
    return out + rest
}

/// A JSON reply cut to `fields` (a dotted name goes into objects): an object becomes a flat object of the fields it
/// has, in `fields` order, `{"state":"on","attributes.brightness":128}`; an array, an array of those for its objects.
/// Nothing for [] or a reply that isn't JSON.
public func keepFields(_ body: Data, _ fields: [String]) -> Data {
    guard !fields.isEmpty, let any = try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed])
    else { return Data() }
    func json(_ v: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }
    func lookup(_ o: [String: Any], _ path: String) -> Any? {
        var at: Any? = o
        for part in path.split(separator: ".") { at = (at as? [String: Any])?[String(part)] }
        return at
    }
    func one(_ o: [String: Any]) -> String {
        "{" + fields.compactMap { f in lookup(o, f).map { json(f) + ":" + json($0) } }.joined(separator: ",") + "}"
    }
    if let o = any as? [String: Any] { return Data(one(o).utf8) }
    if let a = any as? [Any] { return Data(("[" + a.compactMap { ($0 as? [String: Any]).map(one) }.joined(separator: ",") + "]").utf8) }
    return Data()
}

private func replacing(_ d: Data, _ what: Data, with: Data) -> Data {
    var out = Data(), from = d.startIndex
    while let r = d.range(of: what, in: from..<d.endIndex) {
        out += d[from..<r.lowerBound] + with
        from = r.upperBound
    }
    return out + d[from...]
}

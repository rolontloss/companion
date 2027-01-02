import Foundation
import Testing
@testable import WireKit

// Phone-only values (docs/miniapp-rpc.md, "Phone-only values") against the `phone_only` vectors of rpc-vectors.json,
// which Android's PhoneOnlyTest reads too.

private struct V: Decodable {
    struct Request: Decodable {
        struct Call: Decodable { let method: String, url: String, body: String }
        let note: String, messages: [String], request: Call?, keep: [String]?, bad: Bool?
    }
    struct Keep: Decodable { let note: String, body: String, keep: [String], out: String }
    struct Scrub: Decodable { let note: String, values: [String: String], body: String, out: String }
    struct WatchStorage: Decodable { let read: [String], ok: [String] }
    let storage: [String: String], watch_storage: WatchStorage, requests: [Request], keep: [Keep], scrub: [Scrub]
}

private func vectors() throws -> V {
    let url = try #require(Bundle.module.url(forResource: "rpc-vectors", withExtension: "json"))
    struct File: Decodable { let phone_only: V }
    return try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).phone_only
}

@Test func phoneOnlyRequestsFillOnThePhone() throws {
    let v = try vectors()
    for c in v.requests {
        guard case .call(_, let method, let args)? = parseRequest(hex(c.messages[0])) else { Issue.record("\(c.note)"); continue }
        let sent: (method: String, url: Data, body: Data)? = method == RPCMethod.http
            ? ("GET", args, Data()) : splitHTTPCall(Data(args.dropFirst(2)))
        let got = sent.flatMap { s in
            try? phoneOnlyCall(method: s.method, url: s.url, body: s.body) { v.storage[$0].map { Data($0.utf8) } }
        }
        if c.bad == true {
            #expect(got == nil, "\(c.note)")
        } else {
            let r = try #require(c.request, "\(c.note)")
            #expect(got?.call == HTTPCall(method: r.method, url: URL(string: r.url)!, body: hex(r.body)), "\(c.note)")
            #expect(got?.keep == c.keep, "\(c.note)")
        }
    }
}

@Test func phoneOnlyRepliesKeepOnlyTheirFields() throws {
    for c in try vectors().keep {
        #expect(String(decoding: keepFields(Data(c.body.utf8), c.keep), as: UTF8.self) == c.out, "\(c.note)")
    }
}

@Test func phoneOnlyValuesNeverGoBack() throws {
    for c in try vectors().scrub {
        let p = PhoneOnlyCall(call: HTTPCall(method: "GET", url: URL(string: "https://a.b")!), keep: nil,
                              values: c.values.mapValues { Data($0.utf8) })
        #expect(String(decoding: p.reply(Data(c.body.utf8)), as: UTF8.self) == c.out, "\(c.note)")
    }
}

private func call(_ method: UInt8, _ args: [UInt8], id: UInt8 = 1) -> Data { Data("R1Q".utf8) + [id, method] + args }

@Test @MainActor func phoneOnlyStorageIsThePagesAlone() async throws {
    let v = try vectors(), h = FakeHost()
    for (k, value) in v.storage { try h.state.storage.put("app", k, Data(value.utf8)) }
    func status(_ m: Data) async -> UInt8? { await answer(m, package: "app", host: h)?.first?[4] }
    for k in v.watch_storage.read {
        #expect(await status(call(RPCMethod.storageGet, Array(k.utf8))) == RPCStatus.badRequest.rawValue, "read \(k)")
        #expect(await status(call(RPCMethod.storagePut, [0, 1, UInt8(k.utf8.count)] + Array(k.utf8) + [1]))
                == RPCStatus.badRequest.rawValue, "write \(k)")
        #expect(await status(call(RPCMethod.storageDelete, Array(k.utf8))) == RPCStatus.badRequest.rawValue, "delete \(k)")
        #expect(h.state.storage.get("app", k) == Data(v.storage[k]!.utf8), "\(k) is kept")
    }
    for k in v.watch_storage.ok { #expect(await status(call(RPCMethod.storageGet, Array(k.utf8))) == RPCStatus.ok.rawValue) }
}

@Test @MainActor func phoneOnlyRequestRunsCutAndScrubbed() async throws {
    let v = try vectors(), h = FakeHost()
    for (k, value) in v.storage { try h.state.storage.put("app", k, Data(value.utf8)) }
    let read = hex(v.requests[0].messages[0])
    // the grant is the filled host's: the watch never names it
    #expect(await answer(read, package: "app", host: h)?.first?[4] == RPCStatus.ask.rawValue)
    #expect(h.asked == ["app http:ha.example.net"])
    h.given["app"] = ["http:ha.example.net": true]
    // a 5 KB reply, more than the watch takes, is read whole and cut to 42 bytes
    let effects = (0..<600).map { "\"effect \($0)\"" }.joined(separator: ",")
    h.reply = Data(#"{"entity_id":"light.reading_lamp","state":"on","attributes":{"brightness":128,"friendly_name":"Reading lamp","effect_list":[\#(effects)]}}"#.utf8)
    #expect(h.reply.count > httpBodyMax)
    let r = try #require(await answer(read, package: "app", host: h))
    #expect(r[0][4] == RPCStatus.ok.rawValue)
    #expect(h.limits.last == keepDownloadMax)
    let body = Data(r.dropFirst().flatMap { $0.dropFirst(7) })
    #expect(String(decoding: body, as: UTF8.self) == #"{"state":"on","attributes.brightness":128}"#)
    for m in r { #expect(m.range(of: Data("light.".utf8)) == nil && m.range(of: Data("ha.example".utf8)) == nil) }
    // a request without a cut still takes only what the watch can
    h.reply = Data("ok".utf8)
    _ = await answer(call(RPCMethod.http, Array("$_ha$/api/".utf8)), package: "app", host: h)
    #expect(h.limits.last == httpBodyMax)
    #expect(h.calls.last?.url.absoluteString == "https://ha.example.net/api/")
}

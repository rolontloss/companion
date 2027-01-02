import Foundation
import Testing
@testable import WireKit

// The same cases in Android's OAuthTest.
private let ha = OAuthRequest(authorize: "https://ha.example.net/auth/authorize", token: "https://ha.example.net/auth/token",
                              client: "https://fmc.tools/", scope: "")!

@Test func oauthRequests() {
    // RFC 7636, appendix B
    let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
    #expect(oauthChallenge(verifier) == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    #expect(ha.page(verifier: verifier, state: "s")?.absoluteString == "https://ha.example.net/auth/authorize?response_type=code"
        + "&client_id=https%3A%2F%2Ffmc.tools%2F&redirect_uri=fmc%3A%2F%2Fauth&state=s"
        + "&code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM&code_challenge_method=S256")
    let scoped = OAuthRequest(authorize: "https://a.b/x?y=1", token: "https://a.b/t", client: "c", scope: "read a+b")!
    let page = scoped.page(verifier: verifier, state: "s")!.absoluteString
    #expect(page.hasPrefix("https://a.b/x?y=1&response_type=code&") && page.hasSuffix("&scope=read%20a%2Bb"))
    #expect(String(decoding: ha.exchange(code: "a/b", verifier: "v"), as: UTF8.self)
        == "grant_type=authorization_code&code=a%2Fb&redirect_uri=fmc%3A%2F%2Fauth&client_id=https%3A%2F%2Ffmc.tools%2F&code_verifier=v")
    for (a, t, c) in [("http://a.b", "https://a.b", "c"), ("https://a.b", "http://a.b", "c"), ("https://a.b", "https://a.b", ""),
                      ("https://a.b/#x", "https://a.b", "c")] {
        #expect(OAuthRequest(authorize: a, token: t, client: c, scope: "") == nil, "\(a) \(t)")
    }
    #expect(oauthRandom().count == 43 && oauthRandom() != oauthRandom())
}

@Test func oauthCallback() {
    #expect(oauthCode(URL(string: "fmc://auth?code=a%2Fb&state=s")!, state: "s") == "a/b")
    for bad in ["fmc://auth?code=a&state=x", "fmc://auth?code=a", "fmc://auth?error=access_denied&state=s", "fmc://auth"] {
        #expect(oauthCode(URL(string: bad)!, state: "s") == nil, "\(bad)")
    }
}

@Test func oauthTokens() throws {
    let now = Date(timeIntervalSince1970: 1_000)
    func login(_ json: String) -> OAuthLogin? { OAuthLogin(reply: Data(json.utf8), token: ha.token, client: ha.client, now: now) }
    let l = try #require(login(#"{"access_token":"A","token_type":"Bearer","expires_in":1800,"refresh_token":"R"}"#))
    #expect(!l.due(now + 1739) && l.due(now + 1741))
    #expect(String(decoding: l.renewal, as: UTF8.self) == "grant_type=refresh_token&refresh_token=R&client_id=https%3A%2F%2Ffmc.tools%2F")
    let next = try #require(l.renewed(Data(#"{"access_token":"B","expires_in":60}"#.utf8), now: now))
    #expect(next.access == "B" && next.refresh == "R")
    #expect(l.renewed(Data(#"{"access_token":"B","refresh_token":"R2"}"#.utf8), now: now)?.refresh == "R2")
    #expect(login(#"{"access_token":"A"}"#)?.due(.distantFuture) == false)
    for bad in ["", "{}", #"{"access_token":""}"#, #"{"access_token":"a\r\nHost: b"}"#, #"{"access_token":"A","token_type":"mac"}"#] {
        #expect(login(bad) == nil, "\(bad)")
    }
    #expect(oauthEnded(code: 400, reply: Data(#"{"error":"invalid_grant"}"#.utf8)))
    #expect(!oauthEnded(code: 503, reply: Data(#"{"error":"invalid_grant"}"#.utf8)) && !oauthEnded(code: 400, reply: Data("<html>".utf8)))
}

@Test func settingsPageRequests() {
    #expect(settingsCall("POST", "https://HA.example.net/api/template", "{}")?.call.host == "ha.example.net")
    #expect(settingsCall("POST", "https://HA.example.net/api/template", "{}")?.keep == nil)
    let listed = settingsCall("GET", "https://ha.example.net/api/states#keep=entity_id,attributes.friendly_name", "")
    #expect(listed?.call.url.absoluteString == "https://ha.example.net/api/states", "the cut is the phone's, not the host's")
    #expect(listed?.keep == ["entity_id", "attributes.friendly_name"])
    #expect(settingsCall("GET", "https://ha.example.net/api/states#keep=a..b", "") == nil)
    #expect(settingsCall("GET", "https://[2001:db8::1]:8123/api/states", "")?.call.host == "2001:db8::1")
    for (m, u, b) in [("GET", "https://a.b", "x"), ("HEAD", "https://a.b", ""), ("GET", "http://a.b", ""), ("GET", "a.b", "")] {
        #expect(settingsCall(m, u, b) == nil, "\(m) \(u)")
    }
}

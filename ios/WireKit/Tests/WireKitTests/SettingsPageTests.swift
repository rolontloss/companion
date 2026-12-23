import Foundation
import Testing
@testable import WireKit

// The same cases in Android's SettingsPageTest.
@Test func settingsPageHostsAndHeaders() {
    #expect(headerHost("HA.example.net") == "ha.example.net")
    for bad in ["", "https://a.b", "a.b/c", "a.b:8123", "a|b"] { #expect(headerHost(bad) == nil, "\(bad)") }
    #expect(settingsHeader("Authorization", "Bearer x") == HTTPHeader(name: "Authorization", value: "Bearer x"))
    #expect(settingsHeader("X-Key", "") != nil)
    for (n, v) in [("", "v"), ("a b", "v"), ("a:", "v"), ("a", "x\r\nHost: y"), ("a", "ключ")] {
        #expect(settingsHeader(n, v) == nil, "\(n)")
        #expect(settingsSecret(n, v) == nil, "\(n)")
    }
    #expect(settingsSecret("key", "abc") == HTTPHeader(name: "$key", value: "abc"))
    #expect(settingsSecret("$key", "abc") == nil)
}

@Test func settingsPagePolicyComesFirst() throws {
    let d = settingsDocument("<script>page</script>")
    let policy = try #require(d.range(of: "Content-Security-Policy")), bridge = try #require(d.range(of: "window.fmc"))
    #expect(policy.lowerBound < d.range(of: "<script>")!.lowerBound)
    #expect(bridge.lowerBound < d.range(of: "<script>page")!.lowerBound)
    #expect(settingsPageURL("ha-remote").absoluteString
        == "https://raw.githubusercontent.com/fmctools/apps/main/apps/ha-remote/settings.html")
    #expect(settingsPageURL("agenda", figos: true).absoluteString
        == "https://raw.githubusercontent.com/fmctools/apps/main/figos/agenda/settings.html")
}

@Test func onlyAPageSavesLineBreaks() {
    #expect(settingValue("keys\nwallet") == nil)
    #expect(settingValue("keys\nwallet", lines: true) == Data("keys\nwallet".utf8))
    #expect(settingValue("a\rb", lines: true) == nil)
    #expect(settingValue("a\tb", lines: true) == nil)
}

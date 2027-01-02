import Foundation
import Testing
@testable import WireKit

// The same cases in Android's SettingsPageTest.
@Test func settingsPageHostsAndHeaders() {
    #expect(headerHost("HA.example.net") == "ha.example.net")
    for bad in ["", "https://a.b", "a.b/c", "a.b:8123", "a|b", "2001:db8::g", "[a.b]"] { #expect(headerHost(bad) == nil, "\(bad)") }
    #expect(headerHost("my_ha.local") == "my_ha.local", "an underscore in a local name")
    #expect(headerHost("[2001:DB8::1]") == "2001:db8::1" && headerHost("2001:db8::1") == "2001:db8::1", "IPv6, as URL.host gives it")
    #expect(headerHost("::ffff:192.0.2.1") == "::ffff:192.0.2.1")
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
    // a release build reads main whatever commit a nightly was built with
    #expect(settingsPageURL("ha-remote", commit: "8c35e6fa").absoluteString
        == "https://raw.githubusercontent.com/fmctools/apps/main/apps/ha-remote/settings.html")
    #expect(bundledSettingsPagePath("agenda", figos: true) == "SettingsPages/figos/agenda/settings.html")
    #expect(bundledSettingsPagePath("ha-remote") == "SettingsPages/apps/ha-remote/settings.html")
}

@Test func onlyAPageSavesLineBreaks() {
    #expect(settingValue("keys\nwallet") == nil)
    #expect(settingValue("keys\nwallet", lines: true) == Data("keys\nwallet".utf8))
    #expect(settingValue("a\rb", lines: true) == nil)
    #expect(settingValue("a\tb", lines: true) == nil)
}

@Test func bundledSettings() {
    var app = Data("WP2A".utf8) + Data(repeating: 0, count: 60)
    app[8] = 65
    app[36] = 4
    app += Data("FMC1".utf8)
    #expect(splitSettings(app)?.package == app)
    let icons = app + Data("WP2W".utf8) + Data([1, 1, 40, 0]) + Data(repeating: 0, count: 4804)
    var plain = icons
    plain.replaceSubrange((plain.count - 4)..., with: "FMC1".utf8)
    #expect(splitSettings(plain)?.package == plain)
    let bundle = icons + Data("é".utf8) + Data([2, 0, 0, 0]) + Data("FMC1".utf8)
    #expect(splitSettings(bundle)?.package == icons)
    #expect(splitSettings(bundle)?.page == "é")
    for size: UInt8 in [0, 1, 7] {
        var bad = bundle
        bad[bad.count - 8] = size
        #expect(splitSettings(bad) == nil)
    }
}

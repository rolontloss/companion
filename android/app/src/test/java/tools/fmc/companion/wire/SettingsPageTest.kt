package tools.fmc.companion.wire

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

// The same cases as WireKit's SettingsPageTests and SettingLinkTests.
class SettingsPageTest {
    @Test
    fun aTokenIsNoSetting() {
        val fake = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ4In0.c2lnbmF0dXJlLV8" // made up
        for (t in listOf(fake, "Bearer abc", "  bearer abc")) { assertTrue(looksSecret(t), t); assertNull(settingValue(t)) }
        for (ok in listOf("https://ha.example.net", "qr|Gym|0123456789", "eyJ only", "a.b.c", "https://eyJa.b.c")) assertFalse(looksSecret(ok), ok)
        assertNotNull(settingValue("a".repeat(512)))
        assertNotNull(settingValue("keys\nwallet"))
        for (bad in listOf("", "a\rb", "a\tb", "a".repeat(513), "я".repeat(257))) assertNull(settingValue(bad))
    }

    @Test
    fun hostsAndHeaders() {
        assertEquals("ha.example.net", headerHost("HA.example.net"))
        for (bad in listOf("", "https://a.b", "a.b/c", "a.b:8123", "a|b", "2001:db8::g", "[a.b]")) assertNull(headerHost(bad), bad)
        assertEquals("my_ha.local", headerHost("my_ha.local"), "an underscore in a local name")
        assertEquals("2001:db8::1", headerHost("[2001:DB8::1]"), "IPv6, as URI.host gives it, without brackets")
        assertEquals("2001:db8::1", headerHost("2001:db8::1"))
        assertEquals("::ffff:192.0.2.1", headerHost("::ffff:192.0.2.1"))
        assertEquals("Authorization" to "Bearer x", settingsHeader("Authorization", "Bearer x"))
        assertNotNull(settingsHeader("X-Key", ""))
        for ((n, v) in listOf("" to "v", "a b" to "v", "a:" to "v", "a" to "x\r\nHost: y", "a" to "ключ")) {
            assertNull(settingsHeader(n, v), n)
            assertNull(settingsSecret(n, v), n)
        }
        assertEquals("\$key" to "abc", settingsSecret("key", "abc"))
        assertNull(settingsSecret("\$key", "abc"))
    }

    @Test
    fun ourPolicyComesBeforeThePage() {
        val d = settingsDocument("<script>page</script>")
        assertTrue(d.indexOf("Content-Security-Policy") in 0..<d.indexOf("<script>"))
        assertTrue(d.indexOf("window.fmc") < d.indexOf("<script>page"))
    }
}

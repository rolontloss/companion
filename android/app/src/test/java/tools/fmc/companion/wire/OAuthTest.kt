package tools.fmc.companion.wire

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

// The same cases as WireKit's OAuthTests.
class OAuthTest {
    private val ha = OAuthRequest("https://ha.example.net/auth/authorize", "https://ha.example.net/auth/token", "https://fmc.tools/", "")

    @Test
    fun requests() {
        // RFC 7636, appendix B
        val verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        assertEquals("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", oauthChallenge(verifier))
        assertTrue(ha.valid)
        assertEquals("https://ha.example.net/auth/authorize?response_type=code" +
            "&client_id=https%3A%2F%2Ffmc.tools%2F&redirect_uri=fmc%3A%2F%2Fauth&state=s" +
            "&code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM&code_challenge_method=S256", ha.page(verifier, "s"))
        val page = OAuthRequest("https://a.b/x?y=1", "https://a.b/t", "c", "read a+b").page(verifier, "s")
        assertTrue(page.startsWith("https://a.b/x?y=1&response_type=code&") && page.endsWith("&scope=read%20a%2Bb"), page)
        assertEquals("grant_type=authorization_code&code=a%2Fb&redirect_uri=fmc%3A%2F%2Fauth&client_id=https%3A%2F%2Ffmc.tools%2F&code_verifier=v",
            ha.exchange("a/b", "v"))
        for ((a, t, c) in listOf(Triple("http://a.b", "https://a.b", "c"), Triple("https://a.b", "http://a.b", "c"),
            Triple("https://a.b", "https://a.b", ""), Triple("https://a.b/#x", "https://a.b", "c"))) assertFalse(OAuthRequest(a, t, c, "").valid, "$a $t")
        assertEquals(43, oauthRandom().length)
        assertNotEquals(oauthRandom(), oauthRandom())
    }

    @Test
    fun callback() {
        assertEquals("a/b", oauthCode("fmc://auth?code=a%2Fb&state=s", "s"))
        for (bad in listOf("fmc://auth?code=a&state=x", "fmc://auth?code=a", "fmc://auth?error=access_denied&state=s", "fmc://auth", "fmc://auth?code=%"))
            assertNull(oauthCode(bad, "s"), bad)
    }

    @Test
    fun tokens() {
        val now = 1_000_000L
        fun login(json: String) = oauthLogin(json, ha.token, ha.client, now)
        val l = login("""{"access_token":"A","token_type":"Bearer","expires_in":1800,"refresh_token":"R"}""")!!
        assertTrue(!l.due(now + 1739_000) && l.due(now + 1741_000))
        assertEquals("grant_type=refresh_token&refresh_token=R&client_id=https%3A%2F%2Ffmc.tools%2F", l.renewal)
        val next = l.renewed("""{"access_token":"B","expires_in":60}""", now)!!
        assertEquals("B" to "R", next.access to next.refresh)
        assertEquals("R2", l.renewed("""{"access_token":"B","refresh_token":"R2"}""", now)?.refresh)
        val plain = login("""{"access_token":"A"}""")!!
        assertFalse(plain.due(Long.MAX_VALUE))
        for (x in listOf(l, plain)) assertEquals(x, OAuthLogin.from(x.json()))
        for (bad in listOf("", "{}", """{"access_token":""}""", """{"access_token":"a\r\nHost: b"}""", """{"access_token":"A","token_type":"mac"}"""))
            assertNull(login(bad), bad)
        assertTrue(oauthEnded(400, """{"error":"invalid_grant"}"""))
        assertFalse(oauthEnded(503, """{"error":"invalid_grant"}""") || oauthEnded(400, "<html>"))
    }

    @Test
    fun pageRequests() {
        assertEquals("ha.example.net", settingsCall("POST", "https://HA.example.net/api/template", "{}")?.first?.host)
        val listed = settingsCall("GET", "https://ha.example.net/api/states#keep=entity_id,attributes.friendly_name", "")
        assertEquals("https://ha.example.net/api/states", listed?.first?.url, "the cut is the phone's, not the host's")
        assertEquals(listOf("entity_id", "attributes.friendly_name"), listed?.second)
        assertNull(settingsCall("GET", "https://ha.example.net/api/states#keep=a..b", ""))
        assertEquals("2001:db8::1", settingsCall("GET", "https://[2001:db8::1]:8123/api/states", "")?.first?.host)
        assertEquals("my_ha.local", settingsCall("GET", "https://my_ha.local:8123/api/states", "")?.first?.host)
        assertNotNull(settingsCall("GET", "https://a.b/" + "x".repeat(300), ""))
        for ((m, u, b) in listOf(Triple("GET", "https://a.b", "x"), Triple("HEAD", "https://a.b", ""), Triple("GET", "http://a.b", ""), Triple("GET", "a.b", "")))
            assertNull(settingsCall(m, u, b), "$m $u")
    }
}

package tools.fmc.companion

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.net.URLEncoder
import kotlinx.coroutines.CancellationException
import org.json.JSONObject
import tools.fmc.companion.wire.oauthParams
import tools.fmc.companion.wire.oauthRandom

// FMC login: PocketBase `users` at fmc.tools, as fmc_frontend modules/auth/model/auth.api.ts and ios/App/Model/Account.swift.
// Email and password, plus the OAuth2 providers the server has on (Google). Sign-up stays on the site, but OAuth2
// creates an account on first use, so the app offers account deletion (Google Play's account deletion rule).

/** [role]: `users.role`, "" (ordinary), "tester" or "moderator". The server lists the drafts to the last two. */
data class User(val id: String, val email: String, val name: String, val avatar: String = "", val role: String = "") {
    val isModerator get() = role == "moderator"
    /** Nightly builds (drafts) are listed for this account. */
    val nightly get() = role == "tester" || isModerator
    val avatarUrl get() = avatar.takeIf { it.isNotEmpty() }?.let { "$FMC/api/files/users/$id/$it?thumb=100x100" }

    companion object {
        fun from(j: JSONObject) = User(j.getString("id"), j.optString("email"), j.optString("name"), j.optString("avatar"), j.optString("role"))
    }
}

data class OAuthProvider(val name: String, val displayName: String, val authURL: String, val codeVerifier: String) {
    /** The provider's page with PocketBase's redirect and our `state`, as the JS SDK does. */
    fun url(state: String): String {
        val (base, query) = authURL.split("?", limit = 2).let { it[0] to it.getOrElse(1) { "" } }
        val kept = query.split("&").filter { it.isNotEmpty() && !it.startsWith("state=") && !it.startsWith("redirect_uri=") }
        fun enc(s: String) = URLEncoder.encode(s, "UTF-8")
        return base + "?" + (kept + "state=${enc(state)}" + "redirect_uri=${enc(Account.REDIRECT)}").joinToString("&")
    }
}

/** [saved]: the token kept from the last launch; [save] keeps a new one. [base]: another server, for the tests. */
class Account(saved: String?, private val base: String = FMC, private val save: (String?) -> Unit) {
    var token: String? = saved
        private set(value) {
            field = value
            save(value)
        }
    var user by mutableStateOf<User?>(null)
        private set

    /**
     * Checks the stored token, renews it and reads the account again (its role can change on the site); a rejected one
     * signs out, offline keeps it for the next time. At launch and with every firmware check.
     */
    suspend fun restore() {
        val sent = token ?: return
        try {
            val r = auth("auth-refresh", null)
            // signed out, or in as someone else, meanwhile: that stands
            if (token != null && (user == null || user?.id == r.getJSONObject("record").getString("id"))) signedIn(r)
        } catch (e: CancellationException) {
            throw e
        } catch (e: ServerError) {
            if (e.status in setOf(401, 403, 404) && token == sent) signOut()
        } catch (_: Exception) {
        }
    }

    /**
     * The account's own opt-in to nightly builds, the field fmc.tools/nightly sets too. The server takes it from anyone
     * but a moderator, who has them anyway.
     */
    suspend fun setNightly(on: Boolean) {
        val id = user?.id ?: return
        // OkHttp: HttpURLConnection refuses PATCH
        val (status, body) = fetch(api("records/$id"), 15_000, method = "PATCH",
            body = JSONObject().put("role", if (on) "tester" else "").toString().toByteArray(),
            headers = listOf("Authorization" to token.orEmpty(), "Content-Type" to "application/json"))
        if (status !in 200..299) throw serverError(status, String(body))
        val record = User.from(JSONObject(String(body)))
        if (user?.id == id) user = record
    }

    suspend fun providers(): List<OAuthProvider> = runCatching {
        val a = JSONObject(http("GET", api("auth-methods"))).getJSONObject("oauth2").getJSONArray("providers")
        List(a.length()) { a.getJSONObject(it) }.map {
            OAuthProvider(it.getString("name"), it.getString("displayName"), it.getString("authURL"), it.getString("codeVerifier"))
        }
    }.getOrDefault(emptyList())

    suspend fun signIn(email: String, password: String) =
        signedIn(auth("auth-with-password", JSONObject().put("identity", email).put("password", password)))

    /**
     * The provider redirects to fmc.tools, which sends a state of ours ("app_…") back as fmc://auth with the code
     * (fmc_pocketbase pb_hooks/oauth.pb.js). Not PocketBase's realtime connection, as the site and iOS: Android 15+
     * cuts our network while the browser is on top. [open] shows the provider's page; CancellationException when the
     * user comes back without an answer.
     */
    suspend fun signIn(provider: OAuthProvider, open: (String) -> Unit) {
        val state = "app_" + oauthRandom()
        val back = oauthParams(Logins.browser { open(provider.url(state)) } ?: throw CancellationException())
        val code = back["code"].takeIf { back["state"] == state }
            ?: throw ServerError(0, back["error"]?.let { "${provider.displayName}: $it" } ?: str(R.string.sign_in_failed))
        signedIn(auth("auth-with-oauth2", JSONObject().put("provider", provider.name).put("code", code)
            .put("codeVerifier", provider.codeVerifier).put("redirectURL", REDIRECT)
            // Apple's, only on the first sign-in: the name of the new account
            .apply { back["name"]?.let { put("createData", JSONObject().put("name", it)) } }))
    }

    /** Deletes the FMC account (PocketBase users.deleteRule lets a user delete themselves). */
    suspend fun deleteAccount() {
        val u = user ?: return
        http("DELETE", api("records/${u.id}"), token = token)
        signOut()
    }

    fun signOut() {
        token = null
        user = null
    }

    private fun api(path: String) = "$base/api/collections/users/$path"

    private suspend fun auth(path: String, body: JSONObject?) = JSONObject(http("POST", api(path), body ?: JSONObject(), token))

    private fun signedIn(r: JSONObject) {
        token = r.getString("token")
        user = User.from(r.getJSONObject("record"))
    }

    companion object {
        const val SIGN_UP = "$FMC/register"
        const val REDIRECT = "$FMC/api/oauth2-redirect"
    }
}

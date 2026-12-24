package com.arsslensoft.klavidor.passwords

import com.arsslensoft.klavidor.autofill.BreachedSites
import com.arsslensoft.klavidor.autofill.CopyAccount
import com.arsslensoft.klavidor.autofill.HostWarning
import com.arsslensoft.klavidor.autofill.Kind
import com.arsslensoft.klavidor.autofill.LoginEntry
import com.arsslensoft.klavidor.autofill.Pick
import com.arsslensoft.klavidor.autofill.Target
import com.arsslensoft.klavidor.autofill.WarningKind
import com.arsslensoft.klavidor.passkeys.Caller
import com.arsslensoft.klavidor.passkeys.TrustedBrowsers
import com.arsslensoft.klavidor.passkeys.fingerprint
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PasswordCredentialsTest {
    private val chromeCert = ByteArray(32) { 0x11 }
    private val appCert = ByteArray(32) { 0x22 }
    private val browsers = TrustedBrowsers(
        """{"apps":[{"type":"android","info":{"package_name":"com.android.chrome",
            "signatures":[{"build":"release","cert_fingerprint_sha256":"${fingerprint(chromeCert)}"}]}}]}""",
    )

    private fun chrome(origin: String?, forWebsite: Boolean = true) =
        Caller("com.android.chrome", listOf(chromeCert), listOf(chromeCert), false, forWebsite, origin)

    private val app = Caller("com.bank.app", listOf(appCert), listOf(appCert), false, forWebsite = false, origin = null)

    @Test
    fun readsAWebsiteFromATrustedBrowsersHttpsOrigin() {
        assertEquals(Target.web("github.com"), PasswordCredentials.target(chrome("https://github.com"), browsers))
        assertEquals(Target.web("gist.github.com"), PasswordCredentials.target(chrome("https://Gist.GitHub.com:8443"), browsers))
    }

    @Test
    fun readsNoSiteFromAnInsecureOrMissingOrigin() {
        assertNull(PasswordCredentials.target(chrome("http://github.com"), browsers))
        assertNull(PasswordCredentials.target(chrome("http://localhost"), browsers))
        assertNull(PasswordCredentials.target(chrome(null), browsers))
        assertNull(PasswordCredentials.target(chrome("https://user@github.com"), browsers))
    }

    @Test
    fun readsAnAppByItsOriginalCertificate() {
        val target = PasswordCredentials.target(app, browsers) as Target.App
        assertEquals("com.bank.app", target.packageName)
        assertEquals(appCert.joinToString("") { "%02x".format(it) }, target.certificate)
    }

    @Test
    fun readsNoAppFromABrowserItDoesNotKnow() {
        assertNull(PasswordCredentials.target(app, browsers, browser = true))
    }

    @Test
    fun readsNoSiteFromATrustedBrowsersOwnScreens() {
        assertNull(PasswordCredentials.target(chrome(null, forWebsite = false), browsers))
    }

    private val logins = listOf(LoginEntry("v1", "gh", "GitHub", "ada", listOf("github.com")))

    @Test
    fun updatesTheLoginOfTheSameUsernameKeepingItsId() {
        val result = PasswordCredentials.record(Target.web("github.com"), "v1", " Ada ", "pw", logins, emptyList(), "x", 5L) { "new" }!!
        assertTrue(result.update)
        assertEquals("gh", (result.record as LoginRecord.Saved).id)
        assertEquals("GitHub", result.record.name)
    }

    @Test
    fun updatesTheLoginOfASiteTheAppIsLinkedTo() {
        val bank = Target.App("com.bank.app", "aa11")
        val saved = PasswordCredentials.record(bank, "v1", "ada", "pw", logins, emptyList(), "x", 5L, linked = setOf("github.com")) { "new" }!!
        assertTrue(saved.update)
        assertEquals("gh", (saved.record as LoginRecord.Saved).id)
        assertFalse(PasswordCredentials.record(bank, "v1", "ada", "pw", logins, emptyList(), "x", 5L) { "new" }!!.update)
    }

    @Test
    fun addsANewLoginNamedAfterTheSite() {
        val result = PasswordCredentials.record(Target.web("www.example.org"), "v1", "ada", "pw", logins, emptyList(), "x", 5L) { "new" }!!
        assertFalse(result.update)
        val saved = result.record
        assertEquals("new", saved.id)
        assertEquals("example.org", saved.name)
        assertEquals("www.example.org", saved.site)
        assertFalse(saved.generated)
        assertNull(saved.app)
    }

    @Test
    fun namesAnAppsLoginAfterTheApp() {
        val target = Target.App("com.bank.app", "aa")
        val saved = PasswordCredentials.record(target, "v1", null, "pw", logins, listOf(Pick("v1", target, "gh")), "My bank", 5L) { "new" }!!
        // The login picked in that app, with no username typed, isn't the username-less one wanted
        assertNotNull(saved.record.app)
        assertEquals("com.bank.app", saved.record.app!!.packageName)
        assertNull(saved.record.site)
    }

    @Test
    fun savesNothingWithoutAPassword() {
        assertNull(PasswordCredentials.record(Target.web("github.com"), "v1", "ada", "", logins, emptyList(), "x", 5L) { "new" })
    }

    @Test
    fun warnsOnBreachedAndPhishingWebTargetsLikeAutofillDoes() {
        val accounts = listOf(CopyAccount("v1", "a1", "PayPal", "ada", Kind.TOTP, "SHA1", 6, 30, ByteArray(10), listOf("paypal.com")))
        val breached = BreachedSites.parse(BreachedSites.toJson(listOf("github.com", "githhub.com")))

        // Known site in the breach list gets a breach warning
        assertEquals(
            listOf(WarningKind.BREACHED),
            PasswordCredentials.warnings(Target.web("github.com"), logins, accounts, breached).map { it.kind },
        )

        // Lookalike of a login or account domain gets phishing warning before breach warning
        val both = PasswordCredentials.warnings(Target.web("githhub.com"), logins, accounts, breached)
        assertEquals(listOf(WarningKind.LOOKALIKE, WarningKind.BREACHED), both.map { it.kind })
        assertEquals("github.com", both.first().detail)

        val accountLookalike = PasswordCredentials.warnings(Target.web("paypa1.com"), logins, accounts, BreachedSites.NONE)
        assertEquals(listOf(WarningKind.LOOKALIKE), accountLookalike.map { it.kind })
        assertEquals("paypal.com", accountLookalike.single().detail)

        // Confusable punycode host triggers phishing warning
        val confusable = java.net.IDN.toASCII("аррӏе.com", java.net.IDN.ALLOW_UNASSIGNED)
        assertEquals(
            listOf(WarningKind.CONFUSABLE_SCRIPT),
            PasswordCredentials.warnings(Target.web(confusable), logins, accounts, BreachedSites.NONE).map { it.kind },
        )

        // Clean web target and native app targets produce no site warnings
        assertEquals(emptyList<HostWarning>(), PasswordCredentials.warnings(Target.web("github.com"), logins, accounts, BreachedSites.NONE))
        assertEquals(emptyList<HostWarning>(), PasswordCredentials.warnings(Target.App("com.bank.app", "aa"), logins, accounts, breached))
    }
}

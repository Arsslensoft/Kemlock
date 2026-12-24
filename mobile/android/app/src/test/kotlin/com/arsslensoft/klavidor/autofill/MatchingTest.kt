package com.arsslensoft.klavidor.autofill

import com.arsslensoft.klavidor.passkeys.Caller
import com.arsslensoft.klavidor.passkeys.TrustedBrowsers
import com.arsslensoft.klavidor.passkeys.fingerprint
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MatchingTest {
    @Test
    fun matchesADomainAndItsSubdomains() {
        assertTrue(Matching.hostMatches("github.com", "github.com"))
        assertTrue(Matching.hostMatches("gist.github.com", "github.com"))
        assertTrue(Matching.hostMatches("WWW.GitHub.com.", "github.com"))
    }

    @Test
    fun neverMatchesLookAlikes() {
        for (host in listOf("evilgithub.com", "github.com.evil.io", "github.co", "githubcom", "notgithub.com", "")) {
            assertFalse(host, Matching.hostMatches(host, "github.com"))
        }
    }

    @Test
    fun matchesAHostAnyoneCanOpenATenantUnderOnlyExactly() {
        assertTrue(Matching.hostMatches("acme.okta.com", "=acme.okta.com"))
        assertFalse(Matching.hostMatches("evil.okta.com", "=okta.com"))
        assertFalse(Matching.hostMatches("evil.acme.okta.com", "=acme.okta.com"))
    }

    private val accounts = listOf(
        IndexAccount("v1", "gh", "GitHub", listOf("github.com")),
        IndexAccount("v1", "bank", "My bank", emptyList()),
        IndexAccount("v2", "gh2", "GitHub", listOf("github.com")),
    )

    private fun matching(target: Target?, picks: List<Pick> = emptyList()) =
        Matching.matching(target, accounts, picks, { it.vault }, { it.id }, { it.domains }).map { it.id }

    @Test
    fun findsEveryVaultsAccountsForAWebsite() {
        assertEquals(listOf("gh", "gh2"), matching(Target.web("github.com")))
        assertEquals(emptyList<String>(), matching(Target.web("example.com")))
        assertEquals(emptyList<String>(), matching(null))
    }

    @Test
    fun matchesAnAppOnlyByAPickWithTheSameCertificate() {
        val app = Target.App("com.bank.app", "aa11")
        val picks = listOf(Pick("v1", app, "bank"))
        assertEquals(emptyList<String>(), matching(app))
        assertEquals(listOf("bank"), matching(app, picks))
        assertEquals(emptyList<String>(), matching(Target.App("com.bank.app", "bb22"), picks))
        assertEquals(emptyList<String>(), matching(Target.App("com.bank.app", "aa11"), listOf(Pick("v2", app, "bank"))))
    }

    private val chromeCert = ByteArray(32) { 0x11 }
    private val otherCert = ByteArray(32) { 0x22 }
    private val browsers = TrustedBrowsers(
        """{"apps":[{"type":"android","info":{"package_name":"com.android.chrome",
            "signatures":[{"build":"release","cert_fingerprint_sha256":"${fingerprint(chromeCert)}"}]}}]}""",
    )

    private fun app(packageName: String, vararg certs: ByteArray, lineage: List<ByteArray> = certs.toList()) =
        Caller(packageName, certs.toList(), if (certs.size > 1) emptyList() else lineage, certs.size > 1, forWebsite = false, origin = null)

    private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }

    @Test
    fun takesTheWebsiteATrustedBrowserNames() {
        assertEquals(Target.web("github.com"), Matching.target("GitHub.com", "https", app("com.android.chrome", chromeCert), browsers))
        assertEquals(Target.web("github.com"), Matching.target("github.com", "HTTPS", app("com.android.chrome", chromeCert), browsers))
    }

    @Test
    fun knowsNoPlaceATrustedBrowserNamesNoWebsiteFor() {
        // about:blank, a data: page or the browser's own screens: not the browser as an app, where a pick would follow every such page
        val chrome = app("com.android.chrome", chromeCert)
        val picks = listOf(Pick("v1", Target.App("com.android.chrome", hex(chromeCert)), "bank"))
        for (scheme in listOf(null, "https", "data", "about")) {
            val target = Matching.target(null, scheme, chrome, browsers)
            assertNull(scheme, target)
            assertEquals(emptyList<String>(), matching(target, picks))
        }
    }

    @Test
    fun knowsNoWebsiteATrustedBrowserLoadedWithoutHttps() {
        val chrome = app("com.android.chrome", chromeCert)
        // Anyone on the network answers for github.com over http: no account by name, no remembered pick
        val picks = listOf(Pick("v1", Target.web("github.com"), "bank"))
        for (scheme in listOf("http", null, "", "ftp", "https ")) {
            val target = Matching.target("github.com", scheme, chrome, browsers)
            assertNull(scheme, target)
            assertEquals(emptyList<String>(), matching(target, picks))
        }
        assertEquals(listOf("gh", "bank", "gh2"), matching(Matching.target("github.com", "https", chrome, browsers), picks))
    }

    @Test
    fun knowsNoPlaceAnyOtherAppThatShowsAWebPage() {
        // Taken for the app, a login saved or picked in a browser Klavidor doesn't know would follow every page
        val browser = app("org.torproject.torbrowser", otherCert)
        val picks = listOf(Pick("v1", Target.App("org.torproject.torbrowser", hex(otherCert)), "bank"))
        for (target in listOf(
            Matching.target("github.com", "https", browser, browsers),
            Matching.target(null, null, browser, browsers, page = true),
            Matching.target(null, null, browser, browsers, compat = true),
            // Chrome's package name, signed by someone else
            Matching.target("github.com", "https", app("com.android.chrome", otherCert), browsers),
        )) {
            assertNull(target)
            assertEquals(emptyList<String>(), matching(target, picks))
        }
        // With no web page it is matched as itself
        assertEquals(Target.App("org.torproject.torbrowser", hex(otherCert)), Matching.target(null, null, browser, browsers))
        // Nothing to go by without the app's certificates
        assertNull(Matching.target(null, null, null, browsers))
    }

    @Test
    fun namesAnAppByItsOriginalCertificate() {
        val rotated = app("com.bank.app", otherCert, lineage = listOf(chromeCert, otherCert))
        assertEquals(Target.App("com.bank.app", hex(chromeCert)), Matching.target(null, null, rotated, browsers))
        assertEquals(Target.App("com.bank.app", hex(otherCert)), Matching.target(null, null, app("com.bank.app", otherCert, chromeCert), browsers))
    }

    @Test
    fun matchesAWebsitePickOnlyOnItsHost() {
        val picks = listOf(Pick("v1", Target.web("login.mybank.example"), "bank"))
        assertEquals(listOf("bank"), matching(Target.web("login.mybank.example"), picks))
        assertEquals(emptyList<String>(), matching(Target.web("mybank.example"), picks))
    }

    // openspec: add-passwords, task 5.6: logins match as accounts do, by the domains the app wrote
    private val logins = listOf(
        LoginEntry("v1", "mail", "Larkspur Mail", "ada@example.org", listOf("larkspur.example")),
        LoginEntry("v1", "router", "Router", "admin", listOf("=192.168.1.1")),
        LoginEntry("v2", "work", "Larkspur Mail", "ada@work.example", listOf("larkspur.example")),
        LoginEntry("v1", "app", "Banking app", null, emptyList()),
    )

    private fun loginsFor(target: Target?, picks: List<Pick> = emptyList()) =
        Matching.matching(target, logins, picks, { it.vault }, { it.id }, { it.domains }).map { it.id }

    @Test
    fun findsEveryVaultsLoginsForASiteAndItsSubdomains() {
        assertEquals(listOf("mail", "work"), loginsFor(Target.web("larkspur.example")))
        assertEquals(listOf("mail", "work"), loginsFor(Target.web("accounts.larkspur.example")))
        for (host in listOf("larkspur.example.evil.test", "evillarkspur.example", "larkspur.exam")) {
            assertEquals(host, emptyList<String>(), loginsFor(Target.web(host)))
        }
    }

    @Test
    fun matchesALoginOnAnAddressOnlyExactly() {
        assertEquals(listOf("router"), loginsFor(Target.web("192.168.1.1")))
        assertEquals(emptyList<String>(), loginsFor(Target.web("10.192.168.1.1")))
    }

    @Test
    fun matchesALoginInAnAppOnlyByAPickWithTheSameCertificate() {
        val bank = Target.App("com.bank.app", "aa11")
        val picks = listOf(Pick("v1", bank, "app"))
        assertEquals(emptyList<String>(), loginsFor(bank))
        assertEquals(listOf("app"), loginsFor(bank, picks))
        // The same package signed by someone else gets nothing
        assertEquals(emptyList<String>(), loginsFor(Target.App("com.bank.app", "bb22"), picks))
        // An app naming a website the login is for gets nothing either: it is matched as itself
        assertEquals(emptyList<String>(), loginsFor(Target.App("com.evil.app", "cc33")))
    }
}

class MatchingLinkedTest {
    private val app = Target.App("com.netflix.mediaclient", "ab12")
    private val web = Target.Web("netflix.com")

    private fun logins(vararg domains: List<String>) = domains.mapIndexed { i, d -> LoginEntry("v", "l$i", "Login $i", null, d) }

    private fun matching(target: Target?, accounts: List<LoginEntry>, picks: List<Pick> = emptyList(), linked: Set<String> = emptySet()) =
        Matching.matching(target, accounts, picks, { it.vault }, { it.id }, { it.domains }, linked).map { it.id }

    @Test
    fun anAppGetsTheLoginsOfTheSitesThatNameIt() {
        val all = logins(listOf("netflix.com"), listOf("github.com"), listOf("=netflix.net"))
        assertEquals(emptyList<String>(), matching(app, all))
        assertEquals(listOf("l0"), matching(app, all, linked = setOf("netflix.com")))
        assertEquals(listOf("l0", "l2"), matching(app, all, linked = setOf("netflix.com", "netflix.net")))
    }

    @Test
    fun theAppStillGetsTheLoginsPickedInIt() {
        val all = logins(listOf("netflix.com"), listOf("github.com"))
        val picks = listOf(Pick("v", app, "l1"))
        assertEquals(listOf("l0", "l1"), matching(app, all, picks, setOf("netflix.com")))
        assertEquals(listOf("l1"), matching(app, all, picks))
    }

    @Test
    fun aLinkMakesNothingOfAWebsiteOrAnotherApp() {
        val all = logins(listOf("github.com"))
        assertEquals(emptyList<String>(), matching(web, all, linked = setOf("github.com")))
        assertEquals(emptyList<String>(), matching(null, all, linked = setOf("github.com")))
    }

    @Test
    fun aCompatModeBrowserNamesItsSiteWithNoScheme() {
        val chrome = com.arsslensoft.klavidor.passkeys.Caller("com.android.chrome", listOf(ByteArray(32)), listOf(ByteArray(32)), false, forWebsite = false, origin = null)
        val trusting = com.arsslensoft.klavidor.passkeys.TrustedBrowsers(
            """{"apps":[{"type":"android","info":{"package_name":"com.android.chrome","signatures":[{"build":"release","cert_fingerprint_sha256":"${ByteArray(32).joinToString(":") { "%02X".format(it) }}"}]}}]}""",
        )
        assertEquals(null, Matching.target("github.com", null, chrome, trusting))
        assertEquals(Target.Web("github.com"), Matching.target("github.com", null, chrome, trusting, compat = true))
        assertEquals(Target.Web("github.com"), Matching.target("github.com", "https", chrome, trusting))
        // Compatibility mode doesn't make an http page a known site
        assertEquals(null, Matching.target("github.com", "http", chrome, trusting, compat = true))
    }

    @Test
    fun matchesAnIpv6AddressHoweverItIsWritten() {
        for (host in listOf("[fd00::1]", "fd00::1", "[FD00::1]", "fd00:0:0:0:0:0:0:1", "FD00:0000::0000:0001")) {
            assertTrue(host, Matching.hostMatches(host, "=[fd00::1]"))
        }
        assertFalse(Matching.hostMatches("[fd00::2]", "=[fd00::1]"))
        assertFalse(Matching.hostMatches("fd00::1:0", "=[fd00::1]"))
    }

    @Test
    fun writesZeroRunsAndMappedAddressesAsTheAppDoes() {
        assertEquals("[::]", Matching.canonicalIPv6("0:0:0:0:0:0:0:0"))
        assertEquals("[::1]", Matching.canonicalIPv6("::0001"))
        // The first of two runs as long, and never a run of one
        assertEquals("[2001::1:0:0:1]", Matching.canonicalIPv6("2001:0:0:0:1:0:0:1"))
        assertEquals("[2001:db8::1:0:0:1]", Matching.canonicalIPv6("2001:db8:0:0:1:0:0:1"))
        assertEquals("[2001:db8:0:1:1:1:1:1]", Matching.canonicalIPv6("2001:db8:0:1:1:1:1:1"))
        assertEquals("[::ffff:c0a8:1]", Matching.canonicalIPv6("::FFFF:192.168.0.1"))
        assertTrue(Matching.hostMatches("[::ffff:192.168.0.1]", "=[::ffff:c0a8:1]"))
        // IPv4 itself is another host than its mapped form
        assertFalse(Matching.hostMatches("192.168.0.1", "=[::ffff:c0a8:1]"))
    }

    @Test
    fun neverMatchesAZoneIdOrWhatIsNoAddress() {
        for (host in listOf("fe80::1%eth0", "[fe80::1%25eth0]", "[fe80::1", "fe80:::1", "1::2::3", "nas:5000", "[::1]:80")) {
            assertFalse(host, Matching.hostMatches(host, "=[fe80::1]"))
        }
        assertNull(Matching.canonicalIPv6("example.com"))
        assertNull(Matching.canonicalIPv6("1:2:3:4:5:6:7:8:9"))
        assertNull(Matching.canonicalIPv6("::1.2.3.04"))
    }
}

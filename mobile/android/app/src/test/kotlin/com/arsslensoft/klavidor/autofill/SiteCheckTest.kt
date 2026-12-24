package com.arsslensoft.klavidor.autofill

import com.arsslensoft.klavidor.passkeys.Caller
import com.arsslensoft.klavidor.passkeys.TrustedBrowsers
import com.arsslensoft.klavidor.passkeys.fingerprint
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SiteCheckTest {
    private val cert = ByteArray(32) { 0x11 }
    private val browsers = TrustedBrowsers(
        """{"apps":[{"type":"android","info":{"package_name":"com.android.chrome",
            "signatures":[{"build":"release","cert_fingerprint_sha256":"${fingerprint(cert)}"}]}}]}""",
    )
    private val chrome = Caller("com.android.chrome", listOf(cert), listOf(cert), false, forWebsite = false, origin = null)
    private val other = Caller("com.evil.app", listOf(ByteArray(32)), listOf(ByteArray(32)), false, forWebsite = false, origin = null)

    @Test
    fun readsAnHttpsSiteWithNoNotice() {
        assertEquals(SiteCheck.Site("github.com", null), SiteCheck.of("GitHub.com.", "https", chrome, browsers))
    }

    @Test
    fun noticesAnHttpPageAndAnUnsaidScheme() {
        assertEquals(WarningKind.INSECURE, SiteCheck.of("shop.example", "http", chrome, browsers)?.notice)
        assertEquals(WarningKind.UNVERIFIED_SCHEME, SiteCheck.of("shop.example", null, chrome, browsers)?.notice)
        assertEquals(WarningKind.UNVERIFIED_SCHEME, SiteCheck.of("shop.example", "", chrome, browsers)?.notice)
    }

    @Test
    fun takesNoSiteFromAnAppThatIsNotATrustedBrowser() {
        assertNull(SiteCheck.of("github.com", "https", other, browsers))
        assertNull(SiteCheck.of("github.com", "https", null, browsers))
        assertNull(SiteCheck.of(null, "https", chrome, browsers))
        assertNull(SiteCheck.of("  ", "https", chrome, browsers))
    }

    @Test
    fun listsTheWarningsOfASiteInOrder() {
        val breached = BreachedSites.parse(BreachedSites.toJson(listOf("shop.example")))
        val site = SiteCheck.of("shop.example", "http", chrome, browsers)
        assertEquals(listOf(WarningKind.INSECURE, WarningKind.BREACHED), SiteCheck.warnings(site, emptyList(), breached).map { it.kind })
        assertEquals(emptyList<HostWarning>(), SiteCheck.warnings(null, emptyList(), breached))
        assertEquals(emptyList<HostWarning>(), SiteCheck.warnings(SiteCheck.of("github.com", "https", chrome, browsers), listOf("github.com"), BreachedSites.NONE))
    }

    @Test
    fun warnsOfALookalikeOfAKnownSite() {
        val site = SiteCheck.of("githhub.com", "https", chrome, browsers)
        val warnings = SiteCheck.warnings(site, listOf("github.com"), BreachedSites.NONE)
        assertEquals(listOf(WarningKind.LOOKALIKE), warnings.map { it.kind })
        assertEquals("github.com", warnings.single().detail)
    }
}

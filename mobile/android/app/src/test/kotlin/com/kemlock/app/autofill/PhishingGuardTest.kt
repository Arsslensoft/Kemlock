package com.kemlock.app.autofill

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PhishingGuardTest {
    private val none = BreachedSites.NONE

    private fun kinds(host: String, known: List<String> = emptyList(), breached: BreachedSites = none) =
        PhishingGuard.assess(host, known, breached).map { it.kind }

    @Test
    fun anOrdinaryHostGetsNoWarning() {
        assertEquals(emptyList<WarningKind>(), kinds("github.com"))
        assertEquals(emptyList<WarningKind>(), kinds("gist.github.com", listOf("github.com")))
        // An address in one alphabet is no homograph
        assertEquals(emptyList<WarningKind>(), kinds("яндекс.рф"))
        assertEquals(emptyList<WarningKind>(), kinds("日本語.jp"))
    }

    @Test
    fun decodesPunycodeBeforeLooking() {
        // "аррӏе.com", in Cyrillic letters that look like apple's
        val unicode = "аррӏе.com"
        val punycode = java.net.IDN.toASCII(unicode)
        assertTrue(punycode.startsWith("xn--"))
        assertEquals(unicode, PhishingGuard.unicodeHost(punycode))
        assertEquals(listOf(WarningKind.CONFUSABLE_SCRIPT), kinds(punycode))
    }

    @Test
    fun warnsOfAddressesThatMixAlphabets() {
        // "apple" with a Cyrillic a
        val host = java.net.IDN.toASCII("аpple.com")
        assertEquals(listOf(WarningKind.MIXED_SCRIPT), kinds(host))
        // Greek and Latin in one name
        assertTrue(PhishingGuard.mixesScripts("gοogle"))
        assertFalse(PhishingGuard.mixesScripts("google"))
        // Japanese writes Han with kana
        assertFalse(PhishingGuard.mixesScripts("日本のサイト"))
    }

    @Test
    fun aHostTheVaultHoldsALoginForIsNotAskedAbout() {
        val host = java.net.IDN.toASCII("аpple.com")
        assertEquals(emptyList<WarningKind>(), kinds(host, listOf(host)))
        assertEquals(emptyList<WarningKind>(), kinds("www.$host", listOf("=$host")))
    }

    @Test
    fun warnsOfALookalikeOfASavedSite() {
        val known = listOf("paypal.com", "github.com", "=okta.com")
        val like = PhishingGuard.assess("paypa1.com", known, none)
        assertEquals(listOf(WarningKind.LOOKALIKE), like.map { it.kind })
        assertEquals("paypal.com", like.single().detail)
        assertEquals(listOf(WarningKind.LOOKALIKE), kinds("rnicrosoft.com", listOf("microsoft.com")))
        assertEquals(listOf(WarningKind.LOOKALIKE), kinds("paypa1.co", listOf("paypal.co")))
        // One letter off, in a long name
        assertEquals(listOf(WarningKind.LOOKALIKE), kinds("githhub.com", known))
        assertEquals(listOf(WarningKind.LOOKALIKE), kinds("gihtub.com", known))
        // The site itself, its subdomains and unrelated sites are fine
        assertEquals(emptyList<WarningKind>(), kinds("paypal.com", known))
        assertEquals(emptyList<WarningKind>(), kinds("www.paypal.com", known))
        assertEquals(emptyList<WarningKind>(), kinds("example.org", known))
        // Short names differing by a letter are different sites, and so is another suffix
        assertEquals(emptyList<WarningKind>(), kinds("ebay.com", listOf("ebaz.com")))
        assertEquals(emptyList<WarningKind>(), kinds("ebay.com", listOf("ebay.fr")))
    }

    @Test
    fun aHomographOfASavedSiteIsALookalikeToo() {
        val host = java.net.IDN.toASCII("pаypal.com")
        assertTrue(WarningKind.LOOKALIKE in kinds(host, listOf("paypal.com")))
        assertTrue(WarningKind.MIXED_SCRIPT in kinds(host, listOf("paypal.com")))
    }

    @Test
    fun warnsOfABreachedSite() {
        val breached = BreachedSites(setOf("adobe.com", "linkedin.com"))
        assertEquals(listOf(WarningKind.BREACHED), kinds("adobe.com", breached = breached))
        assertEquals(listOf(WarningKind.BREACHED), kinds("account.adobe.com", breached = breached))
        assertEquals(emptyList<WarningKind>(), kinds("notadobe.com", breached = breached))
        // A breached site the person holds a login for is still breached
        assertEquals(listOf(WarningKind.BREACHED), kinds("adobe.com", listOf("adobe.com"), breached))
    }

    @Test
    fun theSkeletonFoldsLookalikes() {
        assertEquals(PhishingGuard.skeleton("paypal.com"), PhishingGuard.skeleton("paypa1.com"))
        assertEquals(PhishingGuard.skeleton("paypal.com"), PhishingGuard.skeleton("PayPaI.com"))
        assertEquals(PhishingGuard.skeleton("modern.com"), PhishingGuard.skeleton("modem.com"))
        assertEquals(PhishingGuard.skeleton("my-bank.com"), PhishingGuard.skeleton("mybank.com"))
        assertEquals(PhishingGuard.skeleton("cafe.com"), PhishingGuard.skeleton("café.com"))
    }

    @Test
    fun readsTheBreachFile() {
        val sites = BreachedSites.parse(BreachedSites.toJson(listOf("Adobe.com", "linkedin.com", "adobe.com", " ")))
        assertEquals(2, sites.size)
        assertTrue(sites.contains("adobe.com"))
        assertTrue(sites.contains("ADOBE.com."))
        assertFalse(sites.contains("com"))
        assertFalse(sites.contains("evil.io"))
        assertEquals(0, BreachedSites.parse("{\"v\":2,\"domains\":[\"adobe.com\"]}").size)
        assertEquals(0, BreachedSites.parse("nonsense").size)
        assertNull(PhishingGuard.lookalikeOf("example.org", emptyList()))
    }
}

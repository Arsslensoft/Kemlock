package com.arsslensoft.klavidor.autofill

import com.arsslensoft.klavidor.passkeys.AssetLinksSource
import com.arsslensoft.klavidor.passkeys.Caller
import com.arsslensoft.klavidor.passkeys.OfflineAssetLinks
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

private val signer = ByteArray(32) { it.toByte() }

private fun app(packageName: String = "com.netflix.mediaclient") = Caller(packageName, listOf(signer), listOf(signer), false, forWebsite = false, origin = null)

private fun links(packageName: String, vararg prints: ByteArray, relation: String = "delegate_permission/common.get_login_creds") =
    """[{"relation":["$relation"],"target":{"namespace":"android_app","package_name":"$packageName","sha256_cert_fingerprints":[${
        prints.joinToString(",") { p -> "\"" + p.joinToString(":") { "%02X".format(it) } + "\"" }
    }]}}]"""

private class MemoryCache : LinkCache {
    val map = HashMap<String, LinkEntry>()

    override fun get(key: String) = map[key]

    override fun put(key: String, entry: LinkEntry) {
        map[key] = entry
    }
}

class AppLinksTest {
    private var now = 1_000_000L
    private val asked = mutableListOf<String>()
    private val cache = MemoryCache()
    private val pool = Executors.newFixedThreadPool(2)

    private fun appLinks(answers: Map<String, () -> String>): AppLinks {
        val source = AssetLinksSource { host ->
            synchronized(asked) { asked += host }
            (answers[host] ?: { throw IOException("no such site") })()
        }
        return AppLinks(source, cache, { now }, pool)
    }

    @Test
    fun warmingNeverWaitsForTheNetworkAndTheAnswerIsThereForTheNextRequest() {
        val release = CountDownLatch(1)
        val started = CountDownLatch(1)
        val answered = CountDownLatch(1)
        val source = AssetLinksSource { host ->
            synchronized(asked) { asked += host }
            started.countDown()
            // The site is slow: a request that waited for it would be late, and tell the app so
            assertTrue(release.await(10, TimeUnit.SECONDS))
            links("com.netflix.mediaclient", signer)
        }
        val slowCache = object : LinkCache by cache {
            override fun put(key: String, entry: LinkEntry) {
                cache.put(key, entry)
                answered.countDown()
            }
        }
        val appLinks = AppLinks(source, slowCache, { now }, pool)

        val before = System.nanoTime()
        appLinks.warm(app(), listOf("netflix.com"))
        // Back at once, with the fetch under way and no answer yet
        assertTrue(TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - before) < 1000)
        assertTrue(started.await(10, TimeUnit.SECONDS))
        assertEquals(emptySet<String>(), appLinks.cached(app(), listOf("netflix.com")))

        release.countDown()
        assertTrue(answered.await(10, TimeUnit.SECONDS))
        assertEquals(setOf("netflix.com"), appLinks.cached(app(), listOf("netflix.com")))
        assertEquals(1, asked.size)
    }

    @Test
    fun aLinkedAppKeepsItsSuggestionWhenTheAnswerIsADayOldAndItIsRefreshed() {
        val appLinks = appLinks(mapOf("netflix.com" to { links("com.netflix.mediaclient", signer) }))
        assertEquals(setOf("netflix.com"), appLinks.resolve(app(), listOf("netflix.com")))
        assertEquals(1, asked.size)

        // Past the day: served at once, no gap on the first fill of the day
        now += AppLinks.OK_TTL_MS + 60_000
        assertEquals(setOf("netflix.com"), appLinks.cached(app(), listOf("netflix.com")))
        appLinks.warm(app(), listOf("netflix.com"))
        waitForAsks(2)
        // The answer is fresh again, taken from the day it was asked
        assertEquals(now, cache.get(AppLinks.key("netflix.com", app()))?.at)

        // Past the cap, a positive answer that was not refreshed is no longer served
        now += AppLinks.STALE_MAX_MS
        assertEquals(emptySet<String>(), appLinks.cached(app(), listOf("netflix.com")))
    }

    @Test
    fun anOldNegativeOrFailedAnswerIsNeverServed() {
        val appLinks = appLinks(mapOf("other.example" to { links("com.other.app", signer) }))
        appLinks.resolve(app(), listOf("other.example", "down.example"))
        now += AppLinks.OK_TTL_MS + 60_000
        assertEquals(emptySet<String>(), appLinks.cached(app(), listOf("other.example", "down.example")))
    }

    @Test
    fun aSiteThatIsDownDoesNotTakeAServedAnswerAway() {
        var up = true
        val source = AssetLinksSource { host ->
            synchronized(asked) { asked += host }
            if (up) links("com.netflix.mediaclient", signer) else throw IOException("down")
        }
        val appLinks = AppLinks(source, cache, { now }, pool)
        assertEquals(setOf("netflix.com"), appLinks.resolve(app(), listOf("netflix.com")))

        up = false
        now += AppLinks.OK_TTL_MS + 60_000
        appLinks.warm(app(), listOf("netflix.com"))
        waitForAsks(2)
        assertEquals(setOf("netflix.com"), appLinks.cached(app(), listOf("netflix.com")))
    }

    private fun waitForAsks(count: Int) {
        val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
        while (synchronized(asked) { asked.size } < count && System.nanoTime() < end) Thread.sleep(5)
        // The answer is kept just after the ask is counted
        Thread.sleep(100)
    }

    @Test
    fun warmingAsksOnlyForSitesWithNoFreshAnswer() {
        val appLinks = appLinks(mapOf("netflix.com" to { links("com.netflix.mediaclient", signer) }))
        assertEquals(setOf("netflix.com"), appLinks.resolve(app(), listOf("netflix.com")))
        assertEquals(1, asked.size)
        appLinks.warm(app(), listOf("netflix.com"))
        pool.shutdown()
        assertTrue(pool.awaitTermination(10, TimeUnit.SECONDS))
        assertEquals(1, asked.size)
    }

    @Test
    fun aSiteThatNamesTheAppLinksIt() {
        val appLinks = appLinks(mapOf("netflix.com" to { links("com.netflix.mediaclient", signer) }))
        assertEquals(setOf("netflix.com"), appLinks.resolve(app(), listOf("netflix.com")))
    }

    @Test
    fun aSiteThatNamesAnotherAppOrCertificateDoesNot() {
        val other = ByteArray(32) { 99 }
        val appLinks = appLinks(
            mapOf(
                "netflix.com" to { links("com.other.app", signer) },
                "netflix.net" to { links("com.netflix.mediaclient", other) },
                "netflix.org" to { links("com.netflix.mediaclient", signer, relation = "delegate_permission/common.handle_all_urls") },
            ),
        )
        assertEquals(emptySet<String>(), appLinks.resolve(app(), listOf("netflix.com", "netflix.net", "netflix.org")))
    }

    @Test
    fun keepsAnAnswerForADayAndAsksAgainAfter() {
        val appLinks = appLinks(mapOf("netflix.com" to { links("com.netflix.mediaclient", signer) }))
        assertEquals(setOf("netflix.com"), appLinks.resolve(app(), listOf("netflix.com")))
        assertEquals(1, asked.size)
        now += 23 * 60 * 60 * 1000L
        assertEquals(setOf("netflix.com"), appLinks.cached(app(), listOf("netflix.com")))
        assertEquals(setOf("netflix.com"), appLinks.resolve(app(), listOf("netflix.com")))
        assertEquals(1, asked.size)
        now += 2 * 60 * 60 * 1000L
        // A day old: still served, while the next fill request refreshes it
        assertEquals(setOf("netflix.com"), appLinks.cached(app(), listOf("netflix.com")))
        // The in-memory copy of the asset links file is 5 minutes old at most, so it asks again
        assertEquals(setOf("netflix.com"), appLinks.resolve(app(), listOf("netflix.com")))
        assertEquals(2, asked.size)
    }

    @Test
    fun aSiteThatCantBeReadIsNotAskedAgainForAWhile() {
        val appLinks = appLinks(emptyMap())
        assertEquals(emptySet<String>(), appLinks.resolve(app(), listOf("down.example")))
        assertEquals(emptySet<String>(), appLinks.resolve(app(), listOf("down.example")))
        assertEquals(1, asked.size)
        now += 31 * 60 * 1000L
        appLinks.resolve(app(), listOf("down.example"))
        assertEquals(2, asked.size)
    }

    @Test
    fun aGarbledFileIsAFailureToo() {
        val appLinks = appLinks(mapOf("bad.example" to { "<html>not json" }))
        assertEquals(emptySet<String>(), appLinks.resolve(app(), listOf("bad.example")))
        assertEquals(LinkEntry(linked = false, ok = false, at = now), cache.get(AppLinks.key("bad.example", app())))
    }

    @Test
    fun offlineModeAsksNothingAndKeepsNothing() {
        val inner = AssetLinksSource { host -> synchronized(asked) { asked += host }; links("com.netflix.mediaclient", signer) }
        val appLinks = AppLinks(OfflineAssetLinks({ true }, inner), cache, { now }, pool)
        assertEquals(emptySet<String>(), appLinks.resolve(app(), listOf("netflix.com")))
        assertTrue(asked.isEmpty())
        assertTrue(cache.map.isEmpty())
    }

    @Test
    fun aReSignedAppIsAskedAgain() {
        val appLinks = appLinks(mapOf("netflix.com" to { links("com.netflix.mediaclient", signer) }))
        appLinks.resolve(app(), listOf("netflix.com"))
        val resigned = Caller("com.netflix.mediaclient", listOf(ByteArray(32) { 7 }), listOf(signer), false, forWebsite = false, origin = null)
        assertFalse(AppLinks.key("netflix.com", app()) == AppLinks.key("netflix.com", resigned))
        assertEquals(emptySet<String>(), appLinks.cached(resigned, listOf("netflix.com")))
    }

    @Test
    fun asksForNoMoreThanTheCandidatesNameAfterTheApp() {
        val domains = listOf("netflix.com", "github.com", "=netflixhelp.example", "bank.example", "example.org", "media-client.net")
        assertEquals(listOf("netflix.com", "netflixhelp.example"), AppLinks.candidates("com.netflix.mediaclient", domains).take(2))
        assertFalse("github.com" in AppLinks.candidates("com.netflix.mediaclient", domains))
        assertEquals(listOf("github.com"), AppLinks.candidates("com.github.android", domains))
        // A package with no word of its own names no site
        assertEquals(emptyList<String>(), AppLinks.candidates("com.android.app", domains))
        // Never more than six
        val many = (1..20).map { "bank$it.example" }
        assertEquals(6, AppLinks.candidates("fr.bank.mobile", many).size)
        // Only names a host can have
        assertEquals(emptyList<String>(), AppLinks.candidates("com.github.android", listOf("github", "git hub.com", "")))
    }

    @Test
    fun keepsItsAnswersInAFile() {
        val file = File.createTempFile("links", ".json")
        try {
            file.delete()
            val entry = LinkEntry(linked = true, ok = true, at = now)
            FileLinkCache(file, { now }).put("netflix.com|com.netflix.mediaclient|AA", entry)
            assertEquals(entry, FileLinkCache(file, { now }).get("netflix.com|com.netflix.mediaclient|AA"))
            val negative = LinkEntry(linked = false, ok = true, at = now)
            FileLinkCache(file, { now }).put("no.example|a|b", negative)
            // A negative answer older than a day goes when the next is kept; a positive one stays, to be served while refreshed
            now += AppLinks.OK_TTL_MS + 1
            FileLinkCache(file, { now }).put("other.example|a|b", LinkEntry(linked = false, ok = true, at = now))
            assertEquals(null, FileLinkCache(file, { now }).get("no.example|a|b"))
            assertEquals(entry, FileLinkCache(file, { now }).get("netflix.com|com.netflix.mediaclient|AA"))
            // ...and goes at the cap
            now += AppLinks.STALE_MAX_MS
            FileLinkCache(file, { now }).put("another.example|a|b", LinkEntry(linked = false, ok = true, at = now))
            assertEquals(null, FileLinkCache(file, { now }).get("netflix.com|com.netflix.mediaclient|AA"))
        } finally {
            file.delete()
        }
    }
}

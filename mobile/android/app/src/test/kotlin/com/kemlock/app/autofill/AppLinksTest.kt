package com.kemlock.app.autofill

import com.kemlock.app.passkeys.AssetLinksSource
import com.kemlock.app.passkeys.Caller
import com.kemlock.app.passkeys.OfflineAssetLinks
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException
import java.util.concurrent.Executors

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
        assertEquals(emptySet<String>(), appLinks.cached(app(), listOf("netflix.com")))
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
            // Answers older than a day go when the next is kept
            now += AppLinks.OK_TTL_MS + 1
            val cache = FileLinkCache(file, { now })
            cache.put("other.example|a|b", LinkEntry(linked = false, ok = true, at = now))
            assertEquals(null, FileLinkCache(file, { now }).get("netflix.com|com.netflix.mediaclient|AA"))
        } finally {
            file.delete()
        }
    }
}

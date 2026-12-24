package com.arsslensoft.klavidor.passkeys

import com.arsslensoft.klavidor.autofill.PasskeyEntry
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class PasskeyListingTest {
    private val pool = Executors.newFixedThreadPool(2)
    private val selfPackage = "com.arsslensoft.klavidor"
    private val appCert = ByteArray(32) { (it * 7 + 1).toByte() }
    private val chromeCert = ByteArray(32) { (it * 5 + 3).toByte() }
    private val otherCert = ByteArray(32) { (it * 11 + 2).toByte() }

    private val browsers = TrustedBrowsers(
        """{"apps":[{"type":"android","info":{"package_name":"com.android.chrome",
            "signatures":[{"build":"release","cert_fingerprint_sha256":"${fingerprint(chromeCert)}"}]}}]}""",
    )

    private val held = listOf(
        PasskeyEntry("main", B64.url(byteArrayOf(1, 2, 3)), "held.example", null, "dQ", "alice", null),
    )

    @After
    fun tearDown() {
        pool.shutdownNow()
    }

    private fun app(packageName: String = "com.example.shop", cert: ByteArray = appCert) =
        Caller(packageName, listOf(cert), listOf(cert), multipleSigners = false, forWebsite = false, origin = null)

    private fun browser(packageName: String = "com.android.chrome", cert: ByteArray = chromeCert, origin: String? = "https://held.example") =
        Caller(packageName, listOf(cert), listOf(cert), multipleSigners = false, forWebsite = true, origin = origin)

    private fun links(packageName: String, cert: ByteArray) =
        """[{"relation":["delegate_permission/common.get_login_creds"],
            "target":{"namespace":"android_app","package_name":"$packageName",
            "sha256_cert_fingerprints":["${fingerprint(cert)}"]}}]"""

    @Test
    fun listingNeverBlocksOnNetworkAndOffersEntriesWhenCacheIsCold() {
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        val asked = mutableListOf<String>()
        val source = AssetLinksSource { host ->
            synchronized(asked) { asked += host }
            started.countDown()
            assertTrue(release.await(10, TimeUnit.SECONDS))
            links("com.example.shop", appCert)
        }
        val check = CallerCheck(browsers, AssetLinks(source, pool = pool))

        val before = System.nanoTime()
        val offered = PasskeyMatching.offer(app(), selfPackage, "held.example", emptyList(), held, check)
        val elapsedMs = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - before)

        // Returned without waiting for the blocked network fetch, offering entries anyway
        assertTrue("expected non-blocking offer, took ${elapsedMs}ms", elapsedMs < 1000)
        assertEquals(listOf("alice"), offered.map { it.userName })
        assertTrue(started.await(10, TimeUnit.SECONDS))
        assertNull(check.cached(app(), "held.example"))

        // Once the background warm finishes, cached() serves the verdict with no second fetch
        release.countDown()
        waitUntil { check.cached(app(), "held.example") != null }
        assertEquals(Verdict.Allowed(CallerCheck.appOrigin(app())), check.cached(app(), "held.example"))
        assertEquals(listOf("alice"), PasskeyMatching.offer(app(), selfPackage, "held.example", emptyList(), held, check).map { it.userName })
        assertEquals(listOf("held.example"), synchronized(asked) { asked.toList() })
    }

    @Test
    fun matchingAndNonMatchingRpIdsTakeTheSameWarmPathWithoutBlocking() {
        val warmCalled = mutableListOf<String>()
        val started = CountDownLatch(2)
        val release = CountDownLatch(1)
        val source = AssetLinksSource { host ->
            synchronized(warmCalled) { warmCalled += host }
            started.countDown()
            assertTrue(release.await(10, TimeUnit.SECONDS))
            "[]"
        }
        val check = CallerCheck(browsers, AssetLinks(source, pool = pool))

        val matched = PasskeyMatching.offer(app(), selfPackage, "held.example", emptyList(), held, check)
        val unmatched = PasskeyMatching.offer(app(), selfPackage, "absent.example", emptyList(), held, check)
        // Even with an empty vault, warm runs through the same path
        val emptyVault = PasskeyMatching.offer(app(), selfPackage, "absent.example", emptyList(), emptyList(), check)

        assertEquals(listOf("alice"), matched.map { it.userName })
        assertEquals(emptyList<PasskeyEntry>(), unmatched)
        assertEquals(emptyList<PasskeyEntry>(), emptyVault)
        assertTrue(started.await(10, TimeUnit.SECONDS))
        assertEquals(setOf("held.example", "absent.example"), synchronized(warmCalled) { warmCalled.toSet() })

        // Once cached as not listed, listing suppresses entries without waiting on the network
        release.countDown()
        waitUntil { check.cached(app(), "held.example") != null }
        assertEquals(Verdict.Refused(Refusal.NOT_LISTED), check.cached(app(), "held.example"))
        assertEquals(emptyList<PasskeyEntry>(), PasskeyMatching.offer(app(), selfPackage, "held.example", emptyList(), held, check))
    }

    @Test
    fun listingRefusesLocalFailuresWithoutAnyNetworkCall() {
        val asked = mutableListOf<String>()
        val source = AssetLinksSource { host ->
            synchronized(asked) { asked += host }
            throw AssertionError("no network fetch expected for $host")
        }
        val check = CallerCheck(browsers, AssetLinks(source, pool = pool))

        assertEquals(listOf("alice"), PasskeyMatching.offer(browser(), selfPackage, "held.example", emptyList(), held, check).map { it.userName })
        assertEquals(emptyList<PasskeyEntry>(), PasskeyMatching.offer(browser(cert = otherCert), selfPackage, "held.example", emptyList(), held, check))
        assertEquals(emptyList<PasskeyEntry>(), PasskeyMatching.offer(browser(origin = "https://evil.example"), selfPackage, "held.example", emptyList(), held, check))
        assertEquals(emptyList<PasskeyEntry>(), PasskeyMatching.offer(app(packageName = selfPackage), selfPackage, "held.example", emptyList(), held, check))
        assertEquals(emptyList<PasskeyEntry>(), PasskeyMatching.offer(app(), selfPackage, "localhost", emptyList(), held, check))
        assertEquals(emptyList<String>(), synchronized(asked) { asked.toList() })
    }

    @Test
    fun selectionFailsClosedOnUnverifiedOrErroredCaller() {
        // An unlisted app offered on a cold cache is refused when the selection screen verifies it
        val unlisted = CallerCheck(browsers, AssetLinks(AssetLinksSource { "[]" }, pool = pool))
        val unlistedVerdict = Result.success("held.example" to unlisted.check(app(), "held.example"))
        assertEquals(PasskeyMatching.GetDecision.Refuse("held.example"), PasskeyMatching.decideGet(unlistedVerdict))

        // An unreachable site fails closed too
        val unreachable = CallerCheck(browsers, AssetLinks(AssetLinksSource { throw IOException("network down") }, pool = pool))
        val unreachableVerdict = Result.success("held.example" to unreachable.check(app(), "held.example"))
        assertEquals(PasskeyMatching.GetDecision.Refuse("held.example"), PasskeyMatching.decideGet(unreachableVerdict))

        // Every refusal other than offline fails closed, as does a thrown error or missing rpId
        for (reason in listOf(Refusal.BAD_RP_ID, Refusal.UNTRUSTED_BROWSER, Refusal.WRONG_SITE, Refusal.NOT_LISTED, Refusal.NO_ASSET_LINKS)) {
            assertEquals(
                reason.name,
                PasskeyMatching.GetDecision.Refuse("held.example"),
                PasskeyMatching.decideGet(Result.success("held.example" to Verdict.Refused(reason))),
            )
        }
        assertEquals(PasskeyMatching.GetDecision.Refuse(null), PasskeyMatching.decideGet(Result.failure(RuntimeException("boom"))))
        assertEquals(PasskeyMatching.GetDecision.Refuse(null), PasskeyMatching.decideGet(Result.success(null to Verdict.Allowed("https://held.example"))))

        // Offline mode never allows signing; it stops at the offline notice
        val offline = CallerCheck(browsers, AssetLinks(OfflineAssetLinks({ true }, AssetLinksSource { links("com.example.shop", appCert) }), pool = pool))
        val offlineVerdict = Result.success("held.example" to offline.check(app(), "held.example"))
        assertEquals(PasskeyMatching.GetDecision.Offline("held.example"), PasskeyMatching.decideGet(offlineVerdict))

        // Only a verified Allowed verdict with an rpId proceeds
        val verified = CallerCheck(browsers, AssetLinks(AssetLinksSource { links("com.example.shop", appCert) }, pool = pool))
        val verifiedVerdict = Result.success("held.example" to verified.check(app(), "held.example"))
        assertEquals(
            PasskeyMatching.GetDecision.Allow("held.example", CallerCheck.appOrigin(app())),
            PasskeyMatching.decideGet(verifiedVerdict),
        )
    }

    private fun waitUntil(condition: () -> Boolean) {
        val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
        while (!condition() && System.nanoTime() < end) Thread.sleep(10)
        assertTrue("timed out waiting for background warm", condition())
    }
}

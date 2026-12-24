package com.arsslensoft.klavidor.autofill

import android.content.Context
import com.arsslensoft.klavidor.passkeys.AssetLinks
import com.arsslensoft.klavidor.passkeys.AssetLinksSource
import com.arsslensoft.klavidor.passkeys.Caller
import com.arsslensoft.klavidor.passkeys.HttpsAssetLinksSource
import com.arsslensoft.klavidor.passkeys.OfflineAssetLinks
import com.arsslensoft.klavidor.passkeys.OfflineException
import com.arsslensoft.klavidor.passkeys.OfflineSetting
import com.arsslensoft.klavidor.passkeys.fingerprint
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.util.concurrent.ExecutorCompletionService
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** What was found out about one site and one app: whether the site's asset links name the app, and when. */
data class LinkEntry(val linked: Boolean, val ok: Boolean, val at: Long)

/** Where the answers are kept between fill requests. */
interface LinkCache {
    fun get(key: String): LinkEntry?

    fun put(key: String, entry: LinkEntry)
}

/** [LinkCache] in a file of the app's private storage: host, package, certificate and verdict, no secret. */
class FileLinkCache(private val file: File, private val clock: () -> Long = System::currentTimeMillis) : LinkCache {
    private val entries = LinkedHashMap<String, LinkEntry>()
    private var loaded = false

    @Synchronized
    private fun load() {
        if (loaded) return
        loaded = true
        try {
            if (!file.exists()) return
            val root = JSONObject(file.readText())
            if (root.optInt("v", -1) != FORMAT_VERSION) return
            val list = root.optJSONArray("entries") ?: return
            for (i in 0 until list.length()) {
                val e = list.optJSONObject(i) ?: continue
                val key = e.optString("k").ifEmpty { continue }
                entries[key] = LinkEntry(e.optBoolean("linked"), e.optBoolean("ok"), e.optLong("at"))
            }
        } catch (_: Exception) {
            entries.clear()
        }
    }

    @Synchronized
    override fun get(key: String): LinkEntry? {
        load()
        return entries[key]
    }

    @Synchronized
    override fun put(key: String, entry: LinkEntry) {
        load()
        entries.remove(key)
        entries[key] = entry
        // Old answers go first, and the file stays small
        val now = clock()
        entries.entries.removeAll { !AppLinks.keeps(it.value, now) }
        while (entries.size > MAX_ENTRIES) entries.remove(entries.keys.first())
        try {
            file.parentFile?.mkdirs()
            val array = JSONArray(entries.map { (k, v) -> JSONObject().put("k", k).put("linked", v.linked).put("ok", v.ok).put("at", v.at) })
            val temp = File(file.parentFile, "${file.name}.tmp")
            temp.writeText(JSONObject().put("v", FORMAT_VERSION).put("entries", array).toString())
            if (!temp.renameTo(file)) temp.delete()
        } catch (_: Exception) {
            // The answer is kept in memory for this process
        }
    }

    private companion object {
        const val MAX_ENTRIES = 400
    }
}

/**
 * Which websites an app is the native app of, so a site's logins are offered in its app without
 * the person having picked them there: the site's Digital Asset Links (`/.well-known/assetlinks.json`)
 * name the app, by package and certificate, with the relation `get_login_creds` ([AssetLinks]).
 * Only over https, and only for sites the vault holds a login for whose name resembles the app's
 * package ([candidates]); an answer is kept a day, a failure half an hour. A fill request
 * answers from what is kept ([cached]) and has the rest asked in the background ([warm]), never
 * waiting for the network. Offline mode asks none.
 */
class AppLinks(
    source: AssetLinksSource,
    private val cache: LinkCache,
    private val clock: () -> Long = System::currentTimeMillis,
    private val pool: ExecutorService = POOL,
) {
    private val assetLinks = AssetLinks(source, clock = clock)

    /**
     * The hosts of [hosts] whose asset links name [app], from what is kept; nothing is fetched. A
     * positive answer a day old is still served, up to [STALE_MAX_MS], while [warm] refreshes it: Android
     * keeps a fill session's response, so an answer that went missing at the day's end would take the
     * suggestion away from a linked app on its first fill every day. A failed or negative answer is not.
     */
    fun cached(app: Caller, hosts: Collection<String>): Set<String> =
        hosts.filter { host -> cache.get(key(host, app))?.let { it.linked && it.ok && servable(it) } == true }.toSet()

    /**
     * Starts asking the sites of [hosts] that [app] has no fresh answer for, and returns at once:
     * a fill request never waits on the network, which would tell an app how long it took, and so
     * whether the vault holds one of the sites its name resembles. The answers are kept for the
     * next request ([cached]). A site already being asked about is not asked twice.
     */
    fun warm(app: Caller, hosts: Collection<String>) {
        for (host in hosts) {
            val key = key(host, app)
            if (cache.get(key)?.let(::valid) == true || !asking.add(key)) continue
            try {
                pool.execute {
                    try {
                        ask(app, host)
                    } catch (_: Exception) {
                        // Asked again by a later request
                    } finally {
                        asking.remove(key)
                    }
                }
            } catch (_: Exception) {
                asking.remove(key)
            }
        }
    }

    /**
     * The hosts of [hosts] whose asset links name [app]: the kept answers, and the answers of
     * the sites not asked about lately, waiting at most [waitMs] for them. What isn't back by
     * then keeps running and is there for the next request.
     */
    fun resolve(app: Caller, hosts: Collection<String>, waitMs: Long = WAIT_MS): Set<String> {
        val linked = cached(app, hosts).toMutableSet()
        val unknown = hosts.filter { host -> cache.get(key(host, app))?.let(::valid) != true }
        if (unknown.isEmpty()) return linked
        val completion = ExecutorCompletionService<Pair<String, Boolean>>(pool)
        unknown.forEach { host -> completion.submit { host to ask(app, host) } }
        val end = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(waitMs)
        repeat(unknown.size) {
            val left = end - System.nanoTime()
            if (left <= 0) return linked
            val done = completion.poll(left, TimeUnit.NANOSECONDS) ?: return linked
            val (host, yes) = try {
                done.get()
            } catch (_: Exception) {
                return@repeat
            }
            if (yes) linked += host
        }
        return linked
    }

    /** Asks [host], and keeps the answer; false for a site that doesn't say, or can't be asked. */
    private fun ask(app: Caller, host: String): Boolean {
        val key = key(host, app)
        return try {
            val listed = assetLinks.lists(host, app)
            cache.put(key, LinkEntry(listed, ok = true, at = clock()))
            listed
        } catch (_: OfflineException) {
            // Not asked, so nothing is learned: it is asked again once offline mode is off
            false
        } catch (_: IOException) {
            failed(key)
        } catch (_: JSONException) {
            failed(key)
        }
    }

    /** A site that can't be read: remembered as such, unless a positive answer is being served, which a bad day doesn't take away. */
    private fun failed(key: String): Boolean {
        val held = cache.get(key)
        if (held != null && held.linked && held.ok && servable(held)) return true
        cache.put(key, LinkEntry(false, ok = false, at = clock()))
        return false
    }

    private fun servable(entry: LinkEntry): Boolean = clock() - entry.at in 0 until STALE_MAX_MS

    private fun valid(entry: LinkEntry): Boolean = clock() - entry.at in 0 until (if (entry.ok) OK_TTL_MS else FAILED_TTL_MS)

    companion object {
        const val OK_TTL_MS = 24 * 60 * 60 * 1000L
        const val FAILED_TTL_MS = 30 * 60 * 1000L

        /** How long a positive answer is served after it needs asking again, while it is being refreshed. */
        const val STALE_MAX_MS = 30 * 24 * 60 * 60 * 1000L

        /** Whether the file keeps [entry] at [now]: a positive answer for [STALE_MAX_MS], any other for a day. */
        fun keeps(entry: LinkEntry, now: Long): Boolean = now - entry.at <= (if (entry.linked && entry.ok) STALE_MAX_MS else OK_TTL_MS)

        /** What a fill request waits for the network: the keyboard strip and the field's menu give up not long after. */
        const val WAIT_MS = 2500L
        private const val MAX_CANDIDATES = 6

        // The answers being fetched, by key, for every instance: each fill request makes its own
        private val asking: MutableSet<String> = ConcurrentHashMap.newKeySet()
        private const val PREFERENCES = "CapacitorStorage"
        private val POOL: ExecutorService = Executors.newFixedThreadPool(3) { runnable -> Thread(runnable, "kemlock-app-links").apply { isDaemon = true } }

        // Words every package starts or ends with, which say nothing of whose app it is
        private val genericWords = setOf(
            "com", "org", "net", "io", "app", "apps", "android", "mobile", "client", "main", "prod", "release", "free", "lite", "pro",
            "www", "web", "the", "droid", "mobi",
        )
        private val hostPattern = Regex("^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?$")

        /** The key of the answer for [host] and [app]: its certificates are in it, so a re-signed app is asked again. */
        fun key(host: String, app: Caller): String =
            "${host.lowercase()}|${app.packageName}|${app.signers.map(::fingerprint).sorted().joinToString(",")}"

        /**
         * The hosts among the [domains] of the vault's logins to ask about for the app [packageName]:
         * those with a name part (`netflix` of `netflix.com`) that is, or holds, a word of the
         * package (`com.netflix.mediaclient`), at most [MAX_CANDIDATES], best first. A site the
         * app has nothing to do with is never asked: Klavidor doesn't go through every site of a
         * vault for each app.
         */
        fun candidates(packageName: String, domains: Collection<String>): List<String> {
            val words = packageName.lowercase().split('.', '_').filter { it.length >= 3 && it !in genericWords }
            if (words.isEmpty()) return emptyList()
            return domains.asSequence()
                .map { it.removePrefix("=").lowercase().trimEnd('.') }
                .filter { hostPattern.matches(it) }
                .distinct()
                .mapNotNull { domain ->
                    val labels = domain.split('.').dropLast(1).filter { it.length >= 3 && it !in genericWords }
                    val score = labels.maxOfOrNull { label ->
                        words.maxOfOrNull { word ->
                            when {
                                word == label -> 3
                                label.length >= 4 && word.length >= 4 && (word.contains(label) || label.contains(word)) -> 2
                                else -> 0
                            }
                        } ?: 0
                    } ?: 0
                    if (score > 0) domain to score else null
                }
                .sortedWith(compareByDescending<Pair<String, Int>> { it.second }.thenBy { it.first })
                .take(MAX_CANDIDATES)
                .map { it.first }
                .toList()
        }

        /** Over the app's own storage and the offline setting, as the passkey provider reads them. */
        fun forContext(context: Context): AppLinks {
            val prefs = context.applicationContext.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
            val source = OfflineAssetLinks({ OfflineSetting.isOn(prefs.getString(OfflineSetting.KEY, null)) }, HttpsAssetLinksSource(timeoutMs = 2000))
            return AppLinks(source, sharedCache(context))
        }

        // One cache for the process: every fill request (and the answers still coming in from an earlier one) writes
        // through it, so two writers never share the temp file or load the file twice and drop each other's answers.
        @Volatile
        private var shared: FileLinkCache? = null

        private fun sharedCache(context: Context): FileLinkCache = shared ?: synchronized(this) {
            shared ?: FileLinkCache(File(File(context.applicationContext.noBackupFilesDir, "autofill"), "links.json")).also { shared = it }
        }
    }
}

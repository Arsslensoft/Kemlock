package com.arsslensoft.klavidor.autofill

import com.arsslensoft.klavidor.passkeys.Caller
import com.arsslensoft.klavidor.passkeys.TrustedBrowsers

/**
 * Which accounts a field belongs to. A website's host matches an account's domain when it is
 * that domain or under it, compared label by label: `gist.github.com` matches `github.com`,
 * and `github.com.evil.io` and `evilgithub.com` don't. A domain the app wrote with a leading
 * `=` is a host anyone can open a tenant under, and matches only itself. An app matches the
 * accounts the person picked in it, with the same signing certificate, and the accounts of a
 * site whose Digital Asset Links name the app ([AppLinks]).
 */
object Matching {
    /**
     * Where a fill request's fields are. A website only when [app], the app showing it, is on
     * the list of trusted [browsers] with its certificate: any app can name any website in the
     * structure it hands autofill, and taking its word would fill that site's code into it.
     * And only a website the browser loaded over `https` ([webScheme]): anyone on the network
     * can answer for a site over `http`, so such a page, or one whose scheme the browser doesn't
     * say, is nowhere Klavidor knows, and gets no account by name and no remembered pick. So is
     * a trusted browser's field with no website at all (about:blank, a data: page, the browser's
     * own screens): taken for the browser app, a pick remembered there would be offered on every
     * such page, whoever made it. Any other app showing a web page is nowhere too: one that names
     * a [webDomain], shows HTML fields or is a browser Klavidor doesn't know ([page]), or asks in
     * compatibility mode, which only browsers do. Taken for the app itself, a login saved or
     * picked there would be offered on every site it shows, and another site's save would change
     * it. Otherwise the app itself, by its original certificate, which matches only the accounts
     * picked in it; null when its certificates can't be read.
     *
     * [compat] is a request made in compatibility mode, where Android reads the address out of
     * the browser's own address bar for the apps the service lists (`autofill_service.xml`), a
     * page can't write there, and the scheme isn't said: such a request names the site with no
     * scheme, which the fill screen then warns about ([WarningKind.UNVERIFIED_SCHEME]).
     */
    fun target(webDomain: String?, webScheme: String?, app: Caller?, browsers: TrustedBrowsers, compat: Boolean = false, page: Boolean = false): Target? {
        if (app == null) return null
        if (browsers.trusts(app)) {
            if (webDomain == null) return null
            return if (webScheme.equals("https", ignoreCase = true) || (compat && webScheme == null)) Target.web(webDomain) else null
        }
        if (webDomain != null || page || compat) return null
        // The first signer when there are several, else the original certificate, which a rotation keeps
        val certificate = (if (app.multipleSigners) app.signers else app.lineage).firstOrNull() ?: return null
        return Target.App(app.packageName, certificate.joinToString("") { "%02x".format(it) })
    }

    /** Whether any field of [ids] under [roots] is on a web page: HTML, or under a node that names a web domain. */
    fun <T> onPage(roots: List<FieldNode<T>>, ids: List<T?>): Boolean {
        val wanted = ids.filterNotNull().toSet()
        fun visit(node: FieldNode<T>, above: Boolean): Boolean {
            val page = above || !node.webDomain.isNullOrBlank() || node.htmlTag != null
            return (page && node.id != null && node.id in wanted) || node.children.any { visit(it, page) }
        }
        return roots.any { visit(it, false) }
    }

    fun hostMatches(host: String, domain: String): Boolean {
        val h = host.lowercase().trimEnd('.')
        if (h.isEmpty()) return false
        if (domain.startsWith("=")) {
            val wanted = domain.substring(1)
            // An IPv6 address is written many ways; the app writes it one way. One with a zone id is an interface's own, and never matches.
            return '%' !in h && (h == wanted || canonicalIPv6(h) == wanted)
        }
        return h == domain || h.endsWith(".$domain")
    }

    private val OCTET = Regex("25[0-5]|2[0-4]\\d|1\\d\\d|[1-9]?\\d")

    /**
     * [host], an IPv6 address with or without its brackets, as the app writes a website (core's `canonicalIPv6`): in brackets,
     * lowercase hexadecimal groups, the first longest run of two or more zero groups as `::`. Null when it isn't one. Read here
     * and never by `InetAddress`, which looks up what it doesn't take for an address.
     */
    fun canonicalIPv6(host: String): String? {
        val literal = if (host.startsWith("[")) {
            if (!host.endsWith("]")) return null
            host.substring(1, host.length - 1)
        } else {
            host
        }
        if (':' !in literal || !literal.all { it in "0123456789abcdefABCDEF:." }) return null
        val halves = literal.split("::")
        if (halves.size > 2) return null
        val head = groups(halves[0], last = halves.size == 1) ?: return null
        val tail = if (halves.size == 2) groups(halves[1], last = true) ?: return null else emptyList()
        val missing = 8 - head.size - tail.size
        if (if (halves.size == 2) missing < 1 else missing != 0) return null
        val all = head + List(missing) { 0 } + tail
        var start = -1
        var length = 1
        for (i in 0 until 8) {
            var end = i
            while (end < 8 && all[end] == 0) end++
            if (end - i > length) {
                start = i
                length = end - i
            }
        }
        fun hex(part: List<Int>) = part.joinToString(":") { it.toString(16) }
        val written = if (start < 0) hex(all) else hex(all.subList(0, start)) + "::" + hex(all.subList(start + length, 8))
        return "[$written]"
    }

    /** The 16-bit groups of [text], one side of a `::`; only the [last] side may end in a dotted IPv4 address, which is two. */
    private fun groups(text: String, last: Boolean): List<Int>? {
        if (text.isEmpty()) return emptyList()
        val parts = text.split(':')
        val groups = mutableListOf<Int>()
        for ((i, part) in parts.withIndex()) {
            if ('.' in part) {
                val octets = part.split('.')
                if (!last || i != parts.lastIndex || octets.size != 4 || !octets.all { OCTET.matches(it) }) return null
                val (a, b, c, d) = octets.map { it.toInt() }
                groups += a * 256 + b
                groups += c * 256 + d
            } else {
                if (part.length !in 1..4) return null
                groups += part.toIntOrNull(16) ?: return null
            }
        }
        return groups
    }

    /** [linked] are the hosts whose asset links name the app of [target]; an account of one belongs to that app. */
    fun matches(target: Target, domains: List<String>, picked: Boolean, linked: Set<String> = emptySet()): Boolean = when (target) {
        is Target.Web -> picked || domains.any { hostMatches(target.host, it) }
        is Target.App -> picked || (linked.isNotEmpty() && domains.any { it.removePrefix("=").lowercase() in linked })
    }

    /** The accounts of [accounts] that belong to [target], given the person's [picks]. */
    fun <A> matching(
        target: Target?,
        accounts: List<A>,
        picks: List<Pick>,
        vault: (A) -> String,
        id: (A) -> String,
        domains: (A) -> List<String>,
        linked: Set<String> = emptySet(),
    ): List<A> {
        if (target == null) return emptyList()
        val picked = picks.filter { it.target == target }.map { it.vault to it.account }.toSet()
        return accounts.filter { matches(target, domains(it), (vault(it) to id(it)) in picked, linked) }
    }
}

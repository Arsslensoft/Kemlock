package com.arsslensoft.klavidor.autofill

/**
 * The website of a request made in compatibility mode (`autofill_service.xml`). There Android
 * builds the structure out of the browser's accessibility tree, and the page's address is on the
 * browser's address bar (its own node, beside the page's, never above it), not on the page's
 * nodes as when a browser fills natively. A page can't write to the address bar, which is why a
 * compat request of a trusted browser is trusted as a website at all ([Matching.target]). A page
 * can give its own elements the bar's id, though, so the bar is read only from one of the
 * browser's own views, never from the page's content. The scheme isn't said, or only when the
 * bar shows it. Free of Android classes, for the JVM tests.
 */
object CompatSite {
    /** A site: its host, with the scheme the bar showed (`http` or `https`) when it showed one. */
    data class Address(val host: String, val scheme: String?)

    /** The address bar found on a screen: the site it names, when it names one, and whether the person is typing in it. */
    class Bar(val address: Address?, val focused: Boolean)

    // The ids the browsers of autofill_service.xml give their address bar (Chrome and the Chromium browsers,
    // Firefox and Fenix, Samsung Internet, Opera), as password managers that read compat mode know them.
    private val barIds = setOf(
        "url_bar",
        "url_bar_title",
        "location_bar_edit_text",
        "mozac_browser_toolbar_url_view",
        "mozac_browser_toolbar_edit_url_view",
        "url_field",
    )

    /** Whether [node] is the browser's address bar: by its id, or a leaf that names a web domain and is no field of the page. */
    fun <T> isBar(node: FieldNode<T>): Boolean {
        val name = node.idEntry?.lowercase()?.substringAfterLast('/')
        if (name != null && name in barIds) return true
        return !node.webDomain.isNullOrBlank() && node.children.isEmpty() && node.autofillHints.isEmpty() && node.htmlTag == null
    }

    /**
     * The address bar anywhere under [roots], or null when the screen has none. Only the
     * browser's own views count, outside the page's content; bars that name different hosts
     * name no site.
     */
    fun <T> find(roots: List<FieldNode<T>>): Bar? {
        val named = mutableListOf<Address>()
        var focused = false
        var seen = false

        fun visit(node: FieldNode<T>) {
            if (node.isWebContent) return
            if (node.ownView && isBar(node)) {
                seen = true
                if (node.focused) focused = true
                listOfNotNull(node.webDomain, node.value, node.displayText).firstNotNullOfOrNull(::normalise)?.let {
                    named += if (it.scheme == null) it.copy(scheme = schemeOf(node.webScheme)) else it
                }
            }
            node.children.forEach(::visit)
        }
        roots.forEach(::visit)
        val address = named.firstOrNull()?.takeIf { first -> named.all { it.host == first.host } }
        return if (seen) Bar(address, focused) else null
    }

    /**
     * The site of the fields found: the domain and scheme a node above them named, else, in
     * compat mode, the address bar's.
     */
    fun resolve(domain: String?, scheme: String?, bar: Bar?): Pair<String?, String?> =
        if (domain != null) domain to scheme else (bar?.address?.let { it.host to it.scheme } ?: (null to null))

    private fun schemeOf(scheme: String?): String? = scheme?.lowercase()?.takeIf { it == "http" || it == "https" }

    private val schemePrefix = Regex("^([a-zA-Z][a-zA-Z0-9+.-]*)://")
    private val hostChars = Regex("^[\\p{L}\\p{N}.-]+$")

    /**
     * The host of what an address bar shows (`https://login.example.com/a?b=1`, `example.com/a`,
     * `example.com:8443`): the scheme, user name, port, path, query and fragment taken off, the
     * host lowercased. Null for anything that is no host name: it holds a space (the bar's
     * placeholder, a search), has no dot (`localhost`, a bare word), or is an address of another
     * scheme (`about:blank`, `chrome://flags`).
     */
    fun normalise(text: String?): Address? {
        var rest = text?.trim().orEmpty()
        if (rest.isEmpty() || rest.any { it.isWhitespace() }) return null
        var scheme: String? = null
        schemePrefix.find(rest)?.let {
            scheme = it.groupValues[1].lowercase()
            rest = rest.substring(it.value.length)
        }
        if (scheme != null && scheme != "http" && scheme != "https") return null
        rest = rest.substringBefore('/').substringBefore('?').substringBefore('#').substringAfterLast('@')
        if (rest.startsWith("[")) return null
        if (':' in rest) {
            val port = rest.substringAfterLast(':')
            if (port.isEmpty() || !port.all { it.isDigit() }) return null
            rest = rest.substringBeforeLast(':')
        }
        val host = rest.trimEnd('.').lowercase()
        if (host.isEmpty() || !hostChars.matches(host) || '.' !in host) return null
        val labels = host.split('.')
        if (labels.any { it.isEmpty() || it.startsWith('-') || it.endsWith('-') }) return null
        return Address(host, scheme)
    }
}

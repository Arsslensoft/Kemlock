package com.kemlock.app.autofill

import com.kemlock.app.passkeys.Caller
import com.kemlock.app.passkeys.TrustedBrowsers

/**
 * The website a fill request is on, for the checks made before a fill (the phishing guard). Apart
 * from [Matching.target], which is null for a page not loaded over https, this keeps the host and
 * what is wrong with its scheme, so the fill screen can say so instead of going quiet. Free of
 * Android classes, so the JVM tests hold it.
 */
object SiteCheck {
    /** A website seen in a trusted browser: its [host], and [notice] when its scheme isn't known to be https. */
    data class Site(val host: String, val notice: WarningKind?)

    /**
     * The site of the fields, only from a trusted browser with its certificate (any other app can
     * name any website, so its word is not taken): `http` is [WarningKind.INSECURE], and a browser that
     * doesn't say, as in compatibility mode, [WarningKind.UNVERIFIED_SCHEME].
     */
    fun of(webDomain: String?, webScheme: String?, app: Caller?, browsers: TrustedBrowsers): Site? {
        if (app == null || !browsers.trusts(app)) return null
        val host = webDomain?.trim()?.lowercase()?.trimEnd('.')?.takeIf { it.isNotEmpty() } ?: return null
        val notice = when {
            webScheme.isNullOrBlank() -> WarningKind.UNVERIFIED_SCHEME
            webScheme.equals("https", ignoreCase = true) -> null
            else -> WarningKind.INSECURE
        }
        return Site(host, notice)
    }

    /**
     * The website [target] names, for [warnings], or null when [target] is an app. A [Target.Web]
     * comes from a trusted browser over https, so it carries no scheme notice.
     */
    fun forTarget(target: Target?): Site? = (target as? Target.Web)?.let { Site(it.host, null) }

    /** What the person is told about [site] before a fill, most serious first; nothing for no site, or a sound one. */
    fun warnings(site: Site?, known: Collection<String>, breached: BreachedSites): List<HostWarning> {
        if (site == null) return emptyList()
        val found = PhishingGuard.assess(site.host, known, breached)
        return found.filter { it.kind != WarningKind.BREACHED } + listOfNotNull(site.notice?.let { HostWarning(it) }) + found.filter { it.kind == WarningKind.BREACHED }
    }

    /** What the person is told about [target] before a fill, most serious first; nothing for an app or a sound site. */
    fun warnings(target: Target?, known: Collection<String>, breached: BreachedSites): List<HostWarning> =
        warnings(forTarget(target), known, breached)
}

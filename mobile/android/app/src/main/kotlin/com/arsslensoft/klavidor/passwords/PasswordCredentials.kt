package com.arsslensoft.klavidor.passwords

import android.os.Build
import androidx.annotation.RequiresApi
import com.arsslensoft.klavidor.autofill.BreachedSites
import com.arsslensoft.klavidor.autofill.CopyAccount
import com.arsslensoft.klavidor.autofill.HostWarning
import com.arsslensoft.klavidor.autofill.LoginEntry
import com.arsslensoft.klavidor.autofill.Matching
import com.arsslensoft.klavidor.autofill.Pick
import com.arsslensoft.klavidor.autofill.SiteCheck
import com.arsslensoft.klavidor.autofill.Target
import com.arsslensoft.klavidor.passkeys.Caller
import com.arsslensoft.klavidor.passkeys.CallerCheck
import com.arsslensoft.klavidor.passkeys.TrustedBrowsers

/**
 * Passwords through Credential Manager (Android 14 and up): where a request comes from, and the
 * login a saved password becomes. Free of Android classes, so the JVM tests hold it.
 */
@RequiresApi(Build.VERSION_CODES.O)
object PasswordCredentials {
    /**
     * The site or app a Credential Manager request is for. A website only from a trusted browser
     * that names its origin, and only over https, as [Matching.target] reads an autofill request;
     * an app by its original certificate; null for a browser with no origin of its own to name
     * (its own screens, an untrusted browser's page, any app that is a [browser]) and for anything
     * that can't be read.
     */
    fun target(caller: Caller, browsers: TrustedBrowsers, browser: Boolean = false): Target? {
        if (caller.forWebsite) {
            val host = caller.origin?.let(CallerCheck::hostOf) ?: return null
            // hostOf lets http through for localhost, which is no site for a login
            if (caller.origin?.startsWith("https:", ignoreCase = true) != true) return null
            return Matching.target(host, "https", caller, browsers)
        }
        return Matching.target(null, null, caller, browsers, page = browser)
    }

    /**
     * The breached-site and phishing warnings for a password credential request to [target],
     * matching [com.arsslensoft.klavidor.autofill.AutofillUnlockActivity]'s checks over the vault's domains.
     */
    fun warnings(
        target: Target?,
        logins: Collection<LoginEntry>,
        accounts: Collection<CopyAccount>,
        breached: BreachedSites,
    ): List<HostWarning> = SiteCheck.warnings(
        SiteCheck.forTarget(target),
        logins.flatMap { it.domains } + accounts.flatMap { it.domains },
        breached,
    )

    /**
     * The login a password saved in [vault] becomes, from a request for [target]: an update of the
     * vault's login for the same site or app and username (keeping its id), else a new one named after
     * the site, or the app. Null for a request with no password.
     */
    fun record(
        target: Target,
        vault: String,
        username: String?,
        password: String,
        logins: List<LoginEntry>,
        picks: List<Pick>,
        appLabel: String,
        at: Long,
        linked: Set<String> = emptySet(),
        newId: () -> String,
    ): SaveDecision.Result? {
        if (password.isEmpty()) return null
        val user = username?.trim()?.takeIf(String::isNotEmpty)
        val existing = SaveDecision.existing(target, vault, user, logins, picks, linked)
        val site = (target as? Target.Web)?.host
        val name = existing?.name ?: site?.removePrefix("www.") ?: appLabel
        val app = (target as? Target.App)?.let { InboxApp(it.packageName, it.certificate) }
        return SaveDecision.Result(LoginRecord.Saved(existing?.id ?: newId(), name, user, password, site, app, generated = false, at = at), existing != null)
    }
}

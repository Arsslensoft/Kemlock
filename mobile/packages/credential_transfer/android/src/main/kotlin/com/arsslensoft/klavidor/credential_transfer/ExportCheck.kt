package com.arsslensoft.klavidor.credential_transfer

import android.content.pm.ApplicationInfo

/** Why an export request was turned away. Never told to the other app: it gets a cancel. */
enum class ExportRefusal {
    /** Not started by the system's selector, or started by another app: the immediate caller is wrong. */
    UNTRUSTED_CALLER,

    /** The id of the entry isn't one Klavidor registered: the person didn't pick Klavidor there. */
    UNKNOWN_ENTRY,
}

sealed class ExportVerdict {
    /** The request is the system's, for the entry of [vaultId]. */
    data class Allowed(val vaultId: String) : ExportVerdict()

    data class Refused(val reason: ExportRefusal) : ExportVerdict()
}

/**
 * The two checks the exported activity makes before it does anything else, and before any Dart is
 * called (openspec: plan add-credential-exchange, task 8.4), written without Android's services so
 * that JVM tests can try each: the activity is exported, so any app can start it, and the secret
 * ids and the caller are what tell the system's pick from a forged start.
 *
 * 1. The immediate caller, `Activity.getCallingPackage()`, must be the system's credential
 *    selector, and that package must be a system app. The selector starts the activity for a
 *    result, so a start by anything else, which has no calling package, or another app's, is
 *    turned away. A package name alone proves nothing: on a phone without Play services any app
 *    can be installed under `com.google.android.gms`, so the package must also be part of the
 *    system image ([isSystemApp]), as Play services is, updated or not.
 * 2. From Android 14 (API 34), the app that launched the activity, `Activity.getLaunchedFromPackage()`, and its uid,
 *    `getLaunchedFromUid()`, must be the same system selector ([launcherTrusted]): the calling package is only what the
 *    system says for a start for a result, and this is a second word from the system, about who started the activity. The phone
 *    only gives it when the launcher shares its identity: otherwise the package is null and the uid is `INVALID_UID`, and the
 *    calling package of check 1 is the only word there is. It refuses only when the phone names a launcher that isn't the
 *    system's selector.
 * 3. The entry's secret id must be one Klavidor registered ([ExportNonces]). An app can't guess it.
 *
 * And the URI the export is written to must not be one of Klavidor's own providers ([targetAllowed]).
 * The manifest's `requireContentUriPermissionFromCaller` makes the system check that the caller can
 * write the URI, but only from Android 15 (API 35), so this check is the only one before that.
 */
object ExportCheck {
    /** The selector of Credential Manager's transfer, on phones with Google Play services. */
    val TRUSTED_SELECTORS = setOf("com.google.android.gms")

    /**
     * Whether an app whose `ApplicationInfo.flags` are [flags] is part of the system image: a system app, or
     * a system app that has had an update installed over it (which is what Play services usually is).
     */
    fun isSystemApp(flags: Int): Boolean = flags and (ApplicationInfo.FLAG_SYSTEM or ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) != 0

    /**
     * Whether [callingPackage] is the system's selector: a package in [trusted] that [systemApp] says is a
     * system app. [systemApp] answers false for a package it can't look up. Looks at nothing else.
     */
    fun callerTrusted(callingPackage: String?, systemApp: (String) -> Boolean, trusted: Set<String> = TRUSTED_SELECTORS): Boolean =
        callingPackage != null && callingPackage in trusted && systemApp(callingPackage)

    /**
     * Whether the content URI an export request gives to write to may be written: it must be a `content`
     * URI, with an authority, that is not one of [ownAuthorities], the content providers of Klavidor itself.
     * The importer names the URI, so a request for Klavidor's own provider would have Klavidor write the
     * export into a file of its own. A user id before an `@` (`content://10@authority/..`) and a port are
     * left out of the comparison, and case doesn't matter, so no spelling slips past.
     */
    fun targetAllowed(scheme: String?, authority: String?, ownAuthorities: Set<String>): Boolean {
        if (scheme == null || !scheme.equals("content", ignoreCase = true)) return false
        val name = authority?.substringAfterLast('@')?.substringBefore(':')?.lowercase()
        if (name.isNullOrEmpty()) return false
        return ownAuthorities.none { it.lowercase() == name }
    }

    /** The first Android that tells an activity who launched it, `Activity.getLaunchedFromUid()` and `getLaunchedFromPackage()`. */
    const val LAUNCHER_API = 34

    /**
     * Whether the app that launched the activity is the system's selector, on Android 14 and later. The phone names the launcher
     * only when that app shares its identity; when it doesn't ([launchedFromPackage] null, or [launchedFromUid] below 0, as
     * `Process.INVALID_UID` is) it says nothing, and the calling package, which the caller has been checked by, is the only
     * word there is. When it does name one, [launchedFromPackage] must be in [trusted] and a system app, and its uid the one
     * that package runs as ([uidOf] answers -1 for a package it can't look up). Before API [LAUNCHER_API] the phone doesn't say
     * at all, so [sdk] below it is true.
     */
    fun launcherTrusted(
        sdk: Int,
        launchedFromPackage: String?,
        launchedFromUid: Int,
        uidOf: (String) -> Int,
        systemApp: (String) -> Boolean,
        trusted: Set<String> = TRUSTED_SELECTORS,
    ): Boolean {
        if (sdk < LAUNCHER_API) return true
        // Not said: the launcher didn't share its identity, which is no launcher to refuse
        if (launchedFromPackage == null) return true
        if (launchedFromPackage !in trusted || !systemApp(launchedFromPackage)) return false
        if (launchedFromUid < 0) return true
        val uid = uidOf(launchedFromPackage)
        return uid >= 0 && uid == launchedFromUid
    }

    fun verdict(
        callingPackage: String?,
        credId: String?,
        nonces: ExportNonces,
        systemApp: (String) -> Boolean,
        trusted: Set<String> = TRUSTED_SELECTORS,
    ): ExportVerdict {
        if (!callerTrusted(callingPackage, systemApp, trusted)) return ExportVerdict.Refused(ExportRefusal.UNTRUSTED_CALLER)
        val vault = nonces.vaultOf(credId) ?: return ExportVerdict.Refused(ExportRefusal.UNKNOWN_ENTRY)
        return ExportVerdict.Allowed(vault)
    }
}

package com.arsslensoft.klavidor.credential_transfer

/**
 * What the sheet can tell the person about the app that asked for their items, beyond its name and package (plan
 * add-credential-exchange, task 8.6, finding L4). A name proves nothing and the package name is one string among many, so two
 * things the phone knows are told as a warning when they are not what an app that takes a password manager's export usually is:
 * that it came from an app store (or is part of the phone), and that it is set up on this phone as a credential or autofill
 * service. Neither stops the export, which is the person's to make; both are about a look-alike or a stranger app. Written
 * without Android's services so that JVM tests can try each.
 */
object ImporterVetting {
    /**
     * The installers that are app stores: Google Play, the phone makers' stores, Amazon's, and the community ones that
     * review what they list. The package installer's own names (`com.google.android.packageinstaller`,
     * `com.android.packageinstaller`) and a file manager or browser are not, as an app put on the phone by hand has one of them, and
     * neither is no installer at all (adb).
     */
    val STORES = setOf(
        "com.android.vending",
        "com.sec.android.app.samsungapps",
        "com.amazon.venezia",
        "com.huawei.appmarket",
        "com.xiaomi.mipicks",
        "com.xiaomi.market",
        "com.heytap.market",
        "com.oppo.market",
        "com.vivo.appstore",
        "org.fdroid.fdroid",
        "org.fdroid.basic",
        "com.aurora.store",
    )

    /**
     * Whether an app was put on the phone by a store, or is part of the phone: it came from an installer in [stores] ([installer] is
     * null when the phone doesn't say), or [systemApp] says it is in the system image.
     */
    fun fromStore(installer: String?, systemApp: Boolean, stores: Set<String> = STORES): Boolean = systemApp || (installer != null && installer in stores)

    /**
     * The packages a setting names. The phone keeps the enabled autofill service, and the credential providers, as component
     * names (`com.example.app/com.example.app.Service` or `com.example.app/.Service`), one or several joined by a comma, a colon or a
     * semicolon; the package is what comes before the slash.
     */
    fun packagesOf(setting: String?): Set<String> =
        setting.orEmpty().split(',', ':', ';').map { it.trim().substringBefore('/') }.filter { it.isNotEmpty() }.toSet()

    /**
     * Whether [pkg] is an enabled credential or autofill service, by what [settings] say: true if one names it, false if none
     * does, and null when no setting could be read at all (a phone that keeps them from apps), which says nothing either way.
     */
    fun isProvider(pkg: String, settings: List<String?>): Boolean? {
        val read = settings.filter { !it.isNullOrBlank() }
        if (read.isEmpty()) return null
        return read.any { pkg in packagesOf(it) }
    }
}

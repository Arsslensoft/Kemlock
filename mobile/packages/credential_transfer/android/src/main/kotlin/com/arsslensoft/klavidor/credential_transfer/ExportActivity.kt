package com.arsslensoft.klavidor.credential_transfer

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.credentials.providerevents.IntentHandler
import androidx.credentials.providerevents.exception.ImportCredentialsSystemErrorException
import androidx.credentials.providerevents.transfer.ImportCredentialsResponse
import androidx.credentials.providerevents.transfer.ProviderImportCredentialsRequest
import java.security.SecureRandom
import java.util.concurrent.Executor
import java.util.concurrent.Executors

/**
 * What the system's selector opens when the person picks a Klavidor entry in another app's import
 * (openspec: plan add-credential-exchange, design decision 11, task 8.4). It is exported, so any
 * app can start it: before it does anything it makes the two checks of [ExportCheck], the calling
 * package and the entry's secret id, and a request that fails either ends with a cancel and no Dart
 * is called. It has no screen of its own and reads nothing from the vault.
 *
 * A request that passes is held in [ExportRequests], and the app's own screen
 * (`ExportRequestActivity`, on the process's Flutter engine) is started for a result on top of this
 * one. There Dart waits for the vault to be unlocked, shows what would go, asks the owner and
 * answers through the plugin's channel: [answer] writes the CXF JSON, as bytes that it zeroes afterwards, to the content URI the
 * importer gave, through the library and off the main thread, and ends with `RESULT_OK` (with the library's exception
 * when the write failed, which Dart is told as `writeFailed`). Closing the screen, Back, or the
 * importer's task going away ends with a cancel. The JSON is passed to the library and not kept.
 * Only on Android 8 and later, and only while the `credential_export_enabled` resource is true, which the plugin's
 * build.gradle.kts makes from the define that switches the Dart side on.
 */
class ExportActivity : Activity(), ExportReplier {
    private var asked: ProviderImportCredentialsRequest? = null
    private var ended = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Made again after the process died: the request in memory is gone, and so is any answer
        if (savedInstanceState != null || Build.VERSION.SDK_INT < MIN_API) return refuse()
        // The caller first: the intent is whatever the caller made it, so it is not even parsed for one that
        // isn't the system's selector
        if (!ExportCheck.callerTrusted(callingPackage, ::isSystemApp)) return refuse()
        // From Android 14 the phone also says who launched the activity: that must be the selector too
        if (!launcherTrusted()) return refuse()
        // Whatever the parse or the reads of its result throw, the request is refused, never crashed on
        val pending = try {
            accept()
        } catch (_: Exception) {
            null
        }
        if (pending == null) return refuse()
        ExportRequests.open(pending, this)
        startActivityForResult(Intent().setClassName(packageName, SCREEN).putExtra(EXTRA_REQUEST, pending.id), REQUEST_SCREEN)
    }

    /** [ExportCheck.launcherTrusted] for this activity: who launched it, as the phone says from Android 14. */
    private fun launcherTrusted(): Boolean {
        if (Build.VERSION.SDK_INT < ExportCheck.LAUNCHER_API) return true
        return ExportCheck.launcherTrusted(
            sdk = Build.VERSION.SDK_INT,
            launchedFromPackage = launchedFromPackage,
            launchedFromUid = launchedFromUid,
            uidOf = ::uidOfPackage,
            systemApp = ::isSystemApp,
        )
    }

    /** The uid [pkg] runs as, or -1 for a package that can't be looked up. */
    private fun uidOfPackage(pkg: String): Int = try {
        packageManager.getPackageUid(pkg, 0)
    } catch (_: PackageManager.NameNotFoundException) {
        -1
    } catch (_: RuntimeException) {
        -1
    }

    /**
     * Parses the request and makes the entry check of [ExportCheck]; the request to hold, or null when it
     * isn't one. The caller has been checked by now. Throws what the library throws on an intent it can't read.
     */
    private fun accept(): PendingExport? {
        val request = IntentHandler.retrieveProviderImportCredentialsRequest(intent) ?: return null
        val verdict = ExportCheck.verdict(callingPackage, request.credId, ExportNonces(PreferencesNonceStore(this)), ::isSystemApp)
        if (verdict !is ExportVerdict.Allowed) return null
        // The importer names the URI the export is written to: never one of Klavidor's own providers
        val target = request.uri
        if (!ExportCheck.targetAllowed(target.scheme, target.authority, ownAuthorities())) return null
        val importer = request.callingAppInfo.packageName
        val pending = PendingExport(
            id = ExportNonces.randomHex(SecureRandom(), REQUEST_ID_BYTES),
            vaultId = verdict.vaultId,
            packageName = importer,
            label = labelOf(importer),
            types = request.request.credentialTypes,
            fromStore = ImporterVetting.fromStore(installerOf(importer), isSystemApp(importer)),
            provider = ImporterVetting.isProvider(importer, PROVIDER_SETTINGS.map(::secureSetting)),
        )
        asked = request
        return pending
    }

    /** The authority of every content provider this app declares, the library's and the plugins' included. */
    private fun ownAuthorities(): Set<String> {
        val info = packageManager.getPackageInfo(packageName, PackageManager.GET_PROVIDERS)
        return info.providers.orEmpty().flatMap { it.authority.orEmpty().split(';') }.filter { it.isNotEmpty() }.toSet()
    }

    /**
     * Whether [pkg] is part of the system image, updated or not. False for a package that can't be looked up: a
     * caller the phone can't vouch for is turned away. The plugin's manifest has a `<queries>` entry for the
     * selector's package, so that Android 11's package visibility never hides it.
     */
    private fun isSystemApp(pkg: String): Boolean = try {
        ExportCheck.isSystemApp(packageManager.getApplicationInfo(pkg, 0).flags)
    } catch (_: PackageManager.NameNotFoundException) {
        false
    } catch (_: RuntimeException) {
        false
    }

    /**
     * The package that installed [pkg], or null when the phone doesn't say or [pkg] can't be looked up (the plugin's `<queries>`
     * make the apps that are credential or autofill services visible). Android 11 and later tell the installing package and,
     * apart from it, the one that started the install.
     */
    private fun installerOf(pkg: String): String? = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val source = packageManager.getInstallSourceInfo(pkg)
            source.installingPackageName ?: source.initiatingPackageName
        } else {
            @Suppress("DEPRECATION")
            packageManager.getInstallerPackageName(pkg)
        }
    } catch (_: Exception) {
        null
    }

    /** A secure setting as text, or null when the phone keeps it from apps. */
    private fun secureSetting(name: String): String? = try {
        Settings.Secure.getString(contentResolver, name)
    } catch (_: Exception) {
        null
    }

    /** The importer's name as the phone shows it; its package name when that can't be read. */
    private fun labelOf(importer: String): String = try {
        val info = packageManager.getApplicationInfo(importer, 0)
        packageManager.getApplicationLabel(info).toString().ifBlank { importer }
    } catch (_: PackageManager.NameNotFoundException) {
        importer
    } catch (_: RuntimeException) {
        importer
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        // Dart's answer ends this activity first; the screen going away on its own is a cancel
        if (requestCode == REQUEST_SCREEN && !ended) refuse()
    }

    override fun answer(payload: ByteArray, done: (Boolean) -> Unit): Boolean {
        val request = asked
        if (ended || request == null) {
            // Already over: the request is gone, which Dart is told as such and not as a write that failed
            payload.fill(0)
            return false
        }
        ended = true
        // A fresh intent, never the incoming one: its flags are the caller's to set, and a result that carried
        // FLAG_GRANT_*_URI_PERMISSION would hand the selector a grant on whatever URI the caller named. The
        // library writes the export to the importer's URI and, on a failure, one extra of its own
        var result = Intent()
        // The write is I/O through the importer's content URI: off the main thread, with the bytes zeroed after it
        // whatever happens, and the result set and the activity ended back on the main thread
        ExportAnswer.run(
            background = BACKGROUND,
            main = MAIN,
            payload = payload,
            write = { bytes ->
                // The library takes a String: the only copy of the JSON that can't be zeroed, alive only inside this call
                IntentHandler.setImportCredentialsResponse(this, request.uri, result, ImportCredentialsResponse(String(bytes, Charsets.UTF_8)))
            },
            done = { written ->
                if (!written) {
                    // Whatever the failed write left in the intent is dropped. The exception's text is left out, as it
                    // could name what was being written
                    result = Intent()
                    try {
                        IntentHandler.setImportCredentialsException(result, ImportCredentialsSystemErrorException("The export could not be written"))
                    } catch (_: Exception) {
                        // The importer gets a cancel instead
                        result = Intent()
                    }
                }
                // RESULT_OK even for an exception: the system reads the intent's extras to tell
                setResult(RESULT_OK, result)
                end()
                done(written)
            },
        )
        return true
    }

    override fun refuse() {
        if (ended) return
        ended = true
        setResult(RESULT_CANCELED)
        end()
    }

    private fun end() {
        ExportRequests.closed(this)
        // Whether answered or cancelled: nothing of the transfer stays in Klavidor's cache
        TransferFiles.deleteAfterExport(cacheDir)
        // The app's screen on top, if it is still up
        finishActivity(REQUEST_SCREEN)
        finish()
    }

    override fun onDestroy() {
        // Gone without an answer: the request goes with it
        ended = true
        ExportRequests.closed(this)
        // However the activity went, answered, cancelled, closed by the system or with its task: end() isn't the only
        // way here, and what the library left in Klavidor's cache must not outlive it
        TransferFiles.deleteAfterExport(cacheDir)
        super.onDestroy()
    }

    companion object {
        /** Android 8: the first the transfer works on. */
        const val MIN_API = 26

        /** The app's own screen on the process's engine (`app/exchange/ExportRequestActivity`). */
        const val SCREEN = "com.arsslensoft.klavidor.exchange.ExportRequestActivity"

        const val EXTRA_REQUEST = "com.arsslensoft.klavidor.extra.EXPORT_REQUEST"

        /** The secure settings that name the enabled credential providers and autofill service. */
        private val PROVIDER_SETTINGS = listOf("credential_service", "credential_service_primary", "autofill_service")
        private const val REQUEST_SCREEN = 41
        private const val REQUEST_ID_BYTES = 16

        /** The writes of answers, one at a time. */
        private val BACKGROUND: Executor = Executors.newSingleThreadExecutor()

        private val MAIN_HANDLER = Handler(Looper.getMainLooper())
        private val MAIN = Executor { MAIN_HANDLER.post(it) }
    }
}

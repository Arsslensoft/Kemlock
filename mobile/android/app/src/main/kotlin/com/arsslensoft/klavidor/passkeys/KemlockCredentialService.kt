package com.arsslensoft.klavidor.passkeys

import android.app.PendingIntent
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.os.CancellationSignal
import android.os.OutcomeReceiver
import androidx.annotation.RequiresApi
import androidx.credentials.exceptions.ClearCredentialException
import androidx.credentials.exceptions.CreateCredentialException
import androidx.credentials.exceptions.GetCredentialException
import androidx.credentials.provider.AuthenticationAction
import androidx.credentials.provider.BeginCreateCredentialRequest
import androidx.credentials.provider.BeginCreateCredentialResponse
import androidx.credentials.provider.BeginCreatePasswordCredentialRequest
import androidx.credentials.provider.BeginCreatePublicKeyCredentialRequest
import androidx.credentials.provider.BeginGetCredentialRequest
import androidx.credentials.provider.BeginGetCredentialResponse
import androidx.credentials.provider.BeginGetPasswordOption
import androidx.credentials.provider.BeginGetPublicKeyCredentialOption
import androidx.credentials.provider.CreateEntry
import androidx.credentials.provider.CredentialProviderService
import androidx.credentials.provider.CallingAppInfo
import androidx.credentials.provider.PasswordCredentialEntry
import androidx.credentials.provider.ProviderClearCredentialStateRequest
import androidx.credentials.provider.PublicKeyCredentialEntry
import com.arsslensoft.klavidor.R
import com.arsslensoft.klavidor.autofill.AppLinks
import com.arsslensoft.klavidor.autofill.AutofillStore
import com.arsslensoft.klavidor.autofill.KemlockAutofillService
import com.arsslensoft.klavidor.autofill.Matching
import com.arsslensoft.klavidor.autofill.Target
import com.arsslensoft.klavidor.passwords.PasswordCreateActivity
import com.arsslensoft.klavidor.passwords.PasswordCredentials
import com.arsslensoft.klavidor.passwords.PasswordGetActivity
import com.arsslensoft.klavidor.passwords.SavingVaults
import java.time.Instant
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import kotlin.random.Random

/**
 * Klavidor as a passkey and password provider (design decision 6), from Android 14. It never opens the vault
 * and nothing here needs biometrics: a request to save a passkey gets one entry per vault whose
 * passkeys are on, the vault used last first, and a sign-in request an entry per passkey of the
 * indexes and the provider's own records whose relying party is exactly the request's. Listing
 * warms asset links in the background and consults only cached verdicts so it never blocks on the
 * network or leaks membership via timing; each entry opens [PasskeyCreateActivity] or
 * [PasskeyGetActivity], which verify the caller and ask for biometrics.
 *
 * Passwords go the same way for vaults whose logins are on: a sign-in request gets an entry per login
 * of the indexes that matches the website of a trusted browser's origin (https only) or the app,
 * with the sites whose asset links name it ([AppLinks]), opening [PasswordGetActivity]; a request to
 * save one gets an entry per vault that saves logins, opening [PasswordCreateActivity].
 */
@RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
class KemlockCredentialService : CredentialProviderService() {
    // Asset links come over the network, and StrongBox can be slow
    private val worker: ExecutorService = Executors.newSingleThreadExecutor()

    override fun onDestroy() {
        worker.shutdownNow()
        super.onDestroy()
    }

    override fun onBeginCreateCredentialRequest(
        request: BeginCreateCredentialRequest,
        cancellationSignal: CancellationSignal,
        callback: OutcomeReceiver<BeginCreateCredentialResponse, CreateCredentialException>,
    ) {
        worker.execute {
            val response = try {
                beginCreate(request)
            } catch (_: Exception) {
                BeginCreateCredentialResponse()
            }
            if (!cancellationSignal.isCanceled) callback.onResult(response)
        }
    }

    override fun onBeginGetCredentialRequest(
        request: BeginGetCredentialRequest,
        cancellationSignal: CancellationSignal,
        callback: OutcomeReceiver<BeginGetCredentialResponse, GetCredentialException>,
    ) {
        worker.execute {
            val response = try {
                beginGet(request)
            } catch (_: Exception) {
                BeginGetCredentialResponse()
            }
            if (!cancellationSignal.isCanceled) callback.onResult(response)
        }
    }

    // Klavidor keeps no sign-in state of its own to clear
    override fun onClearCredentialStateRequest(
        request: ProviderClearCredentialStateRequest,
        cancellationSignal: CancellationSignal,
        callback: OutcomeReceiver<Void?, ClearCredentialException>,
    ) = callback.onResult(null)

    private fun beginCreate(request: BeginCreateCredentialRequest): BeginCreateCredentialResponse {
        val none = BeginCreateCredentialResponse()
        if (request is BeginCreatePasswordCredentialRequest) return beginCreatePassword(request)
        if (request !is BeginCreatePublicKeyCredentialRequest) return none
        val info = request.callingAppInfo ?: return none
        val options = try {
            CreationOptions.parse(request.requestJson)
        } catch (_: BadRequestException) {
            return none
        }
        if (!options.acceptsEs256) return none
        val store = PasskeyStore(this)
        val autofill = AutofillStore(this)
        // A vault's inbox key may be there for its logins alone
        val vaults = store.vaults().filter(autofill::takesPasskeys)
        if (vaults.isEmpty()) return none
        if (!CallingApps.verdict(this, info, options.rpId).second.offers) return none

        val counts = (autofill.indexPasskeys() + store.created()).groupingBy { it.vault }.eachCount()
        val prefs = getSharedPreferences(PREFERENCES, MODE_PRIVATE)
        val response = BeginCreateCredentialResponse.Builder()
        for (vault in PasskeyMatching.byLastUse(vaults, autofill::lastWritten)) {
            val name = PasskeyMatching.vaultName(prefs.getString(PasskeyMatching.configKey(vault), null))
                ?: getString(R.string.passkeys_vault_default)
            response.addCreateEntry(
                CreateEntry.Builder(name, pendingIntent(PasskeyCreateActivity.intent(this, vault)))
                    .setPublicKeyCredentialCount(counts[vault] ?: 0)
                    .setLastUsedTime(autofill.lastWritten(vault)?.let(Instant::ofEpochMilli))
                    .setIcon(icon())
                    .build(),
            )
        }
        return response.build()
    }

    private fun beginGet(request: BeginGetCredentialRequest): BeginGetCredentialResponse {
        val info = request.callingAppInfo ?: return BeginGetCredentialResponse()
        val response = BeginGetCredentialResponse.Builder()
        // Biometrics changed: nothing opens until the app is opened, which the action says
        val locked = beginGetPasskeys(request, info, response) or beginGetPasswords(request, info, response)
        if (locked) {
            response.addAuthenticationAction(AuthenticationAction(getString(R.string.passkeys_reopen_action), pendingIntent(PasskeyGetActivity.reopenIntent(this))))
        }
        return response.build()
    }

    /** Adds an entry per matching login of the vaults' indexes for a password request; true when biometrics changed and none could be offered. */
    private fun beginGetPasswords(request: BeginGetCredentialRequest, info: CallingAppInfo, response: BeginGetCredentialResponse.Builder): Boolean {
        val option = request.beginGetCredentialOptions.filterIsInstance<BeginGetPasswordOption>().firstOrNull() ?: return false
        val store = AutofillStore(this)
        val logins = store.indexLogins()
        if (logins.isEmpty()) return false
        val (browsers, _) = CallingApps.check(this)
        val caller = CallingApps.caller(info, browsers)
        if (caller.packageName == packageName) return false
        val target = PasswordCredentials.target(caller, browsers, KemlockAutofillService.isBrowser(this, caller.packageName)) ?: return false
        val linked = if (target is Target.App) {
            val hosts = AppLinks.candidates(caller.packageName, logins.flatMap { it.domains })
            // From the answers kept; the rest is asked in the background, never waited for
            if (hosts.isEmpty()) emptySet() else try {
                val appLinks = AppLinks.forContext(this)
                appLinks.warm(caller, hosts)
                appLinks.cached(caller, hosts)
            } catch (_: Exception) {
                emptySet()
            }
        } else {
            emptySet()
        }
        val (_, picks) = store.suggestions()
        val matches = Matching.matching(target, logins, picks, { it.vault }, { it.id }, { it.domains }, linked)
        if (matches.isEmpty()) return false
        if (!store.isValid()) return true
        for (login in matches) {
            val title = login.username ?: login.name
            response.addCredentialEntry(
                PasswordCredentialEntry.Builder(this, title, pendingIntent(PasswordGetActivity.intent(this, login.vault, login.id)), option)
                    .setDisplayName(if (login.username != null) login.name else null)
                    .setIcon(icon())
                    .build(),
            )
        }
        return false
    }

    /** One create entry per vault that saves logins, for a request to save a password from a site or app Klavidor can name. */
    private fun beginCreatePassword(request: BeginCreatePasswordCredentialRequest): BeginCreateCredentialResponse {
        val none = BeginCreateCredentialResponse()
        val info = request.callingAppInfo ?: return none
        val vaults = SavingVaults.ordered(this)
        if (vaults.isEmpty()) return none
        val (browsers, _) = CallingApps.check(this)
        val caller = CallingApps.caller(info, browsers)
        if (caller.packageName == packageName) return none
        if (PasswordCredentials.target(caller, browsers, KemlockAutofillService.isBrowser(this, caller.packageName)) == null) return none
        val autofill = AutofillStore(this)
        val counts = autofill.indexLogins().groupingBy { it.vault }.eachCount()
        val response = BeginCreateCredentialResponse.Builder()
        for (vault in vaults) {
            response.addCreateEntry(
                CreateEntry.Builder(SavingVaults.name(this, vault), pendingIntent(PasswordCreateActivity.intent(this, vault)))
                    .setPasswordCredentialCount(counts[vault] ?: 0)
                    .setLastUsedTime(autofill.lastWritten(vault)?.let(Instant::ofEpochMilli))
                    .setIcon(icon())
                    .build(),
            )
        }
        return response.build()
    }

    /** Adds an entry per matching passkey; true when biometrics changed and none could be offered. */
    private fun beginGetPasskeys(request: BeginGetCredentialRequest, info: CallingAppInfo, response: BeginGetCredentialResponse.Builder): Boolean {
        val options = request.beginGetCredentialOptions.filterIsInstance<BeginGetPublicKeyCredentialOption>()
        if (options.isEmpty()) return false
        val (browsers, _) = CallingApps.check(this)
        val caller = CallingApps.caller(info, browsers)
        val held = AutofillStore(this).indexPasskeys() + PasskeyStore(this).created()

        var locked = false
        for (option in options) {
            val wanted = try {
                RequestOptions.parse(option.requestJson)
            } catch (_: BadRequestException) {
                continue
            }
            // Warm asset links for every request (matched or not) before matching, and read only
            // cached verdicts so listing never waits on the network or leaks vault membership.
            val matches = PasskeyMatching.offer(
                allowed = wanted.allowed,
                held = held,
                warm = { CallingApps.warm(this, caller, wanted.rpId) },
                cached = { CallingApps.cached(this, caller, wanted.rpId) },
            )
            if (matches.isEmpty()) continue
            if (!AutofillStore(this).isValid()) {
                locked = true
                continue
            }
            for (passkey in matches) {
                response.addCredentialEntry(
                    PublicKeyCredentialEntry.Builder(this, passkey.name, pendingIntent(PasskeyGetActivity.intent(this, passkey.vault, passkey.credentialId)), option)
                        .setDisplayName(passkey.label)
                        .setIcon(icon())
                        .build(),
                )
            }
        }
        return locked
    }

    private fun icon(): Icon = Icon.createWithResource(this, R.mipmap.ic_launcher)

    // Mutable, so the system can add the request the screen reads; explicit, so only Klavidor's screen opens
    private fun pendingIntent(intent: Intent): PendingIntent =
        PendingIntent.getActivity(this, nextRequestCode(), intent, PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    companion object {
        /** Where the app keeps its storage keys (preferences_backend.dart), read here for vault names only. */
        private const val PREFERENCES = "CapacitorStorage"
        /** Starts anywhere, so a new process doesn't reuse the codes of intents an older one still has out. */
        private var requestCode = Random.nextInt(1 shl 30)

        @Synchronized
        private fun nextRequestCode(): Int = ++requestCode
    }
}

package com.arsslensoft.klavidor.passwords

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import androidx.annotation.RequiresApi
import androidx.credentials.CreatePasswordRequest
import androidx.credentials.CreatePasswordResponse
import androidx.credentials.exceptions.CreateCredentialCancellationException
import androidx.credentials.exceptions.CreateCredentialException
import androidx.credentials.exceptions.CreateCredentialUnknownException
import androidx.credentials.provider.PendingIntentHandler
import com.arsslensoft.klavidor.R
import com.arsslensoft.klavidor.autofill.AppLinks
import com.arsslensoft.klavidor.autofill.AutofillStore
import com.arsslensoft.klavidor.autofill.KemlockAutofillService
import com.arsslensoft.klavidor.autofill.Pick
import com.arsslensoft.klavidor.autofill.Target
import com.arsslensoft.klavidor.passkeys.CallingApps
import com.arsslensoft.klavidor.passkeys.PasskeyActivity
import com.arsslensoft.klavidor.passkeys.PasskeyStore
import java.util.UUID

/**
 * Saves the password a site or app asked Credential Manager to keep, in the vault the person
 * picked: sealed to the vault's inbox key, for the app to take in the next time the vault is
 * opened. It opens nothing, so like autofill's save prompt it needs no biometrics; the person's
 * pick of Klavidor's entry in the system's own sheet is the consent. A login the vault already has
 * for that site or app and username is updated, not added again.
 */
@RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
class PasswordCreateActivity : PasskeyActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState != null) return finish()
        val provider = PendingIntentHandler.retrieveProviderCreateCredentialRequest(intent) ?: return finish()
        val request = provider.callingRequest as? CreatePasswordRequest
            ?: return fail(CreateCredentialUnknownException("This entry saves a password"))
        val vault = intent.getStringExtra(EXTRA_VAULT) ?: return finish()
        val store = PasskeyStore(this)
        val autofill = AutofillStore(this)
        if (store.inboxKey(vault) == null || !autofill.takesLogins(vault)) return showMessage(getString(R.string.passwords_cm_off))
        val (browsers, _) = CallingApps.check(this)
        val caller = CallingApps.caller(provider.callingAppInfo, browsers)
        val target = (if (caller.packageName == packageName) null else PasswordCredentials.target(caller, browsers, KemlockAutofillService.isBrowser(this, caller.packageName)))
            ?: return fail(CreateCredentialUnknownException("Klavidor can't name this site or app"))

        background({
            val (_, picks) = autofill.suggestions()
            val label = (target as? Target.Web)?.host ?: KemlockAutofillService.appLabel(this, target)
            val logins = autofill.indexLogins()
            // An app filled from a site it is linked to updates that login, by the answers filling kept
            val linked = if (target is Target.App) {
                val hosts = AppLinks.candidates(caller.packageName, logins.flatMap { it.domains })
                try {
                    if (hosts.isEmpty()) emptySet() else AppLinks.forContext(this).cached(caller, hosts)
                } catch (_: Exception) {
                    emptySet()
                }
            } else {
                emptySet()
            }
            val result = PasswordCredentials.record(
                target, vault, request.id, request.password, logins, picks, label, System.currentTimeMillis(),
                newId = { UUID.randomUUID().toString() }, linked = linked,
            ) ?: throw IllegalArgumentException("No password")
            store.saveLogin(vault, result.record)
            // A login saved in an app is picked for it, so it is suggested by name next time
            if (target is Target.App && !result.update) {
                try {
                    autofill.remember(Pick(vault, target, result.record.id), login = true)
                } catch (_: Exception) {
                    // Saved all the same; the person picks it in the app once
                }
            }
        }) { result ->
            result.fold(
                onSuccess = {
                    val data = Intent()
                    PendingIntentHandler.setCreateCredentialResponse(data, CreatePasswordResponse())
                    setResult(Activity.RESULT_OK, data)
                    finish()
                },
                onFailure = { showMessage(getString(R.string.passwords_cm_save_failed)) },
            )
        }
    }

    override fun cancelled() = fail(CreateCredentialCancellationException("Cancelled"))

    private fun fail(error: CreateCredentialException) {
        val data = Intent()
        PendingIntentHandler.setCreateCredentialException(data, error)
        setResult(Activity.RESULT_OK, data)
        finish()
    }

    companion object {
        fun intent(context: Context, vault: String): Intent = Intent(context, PasswordCreateActivity::class.java).putExtra(EXTRA_VAULT, vault)
    }
}

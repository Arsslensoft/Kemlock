package com.arsslensoft.klavidor.passwords

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.widget.Toast
import androidx.annotation.RequiresApi
import androidx.credentials.GetCredentialResponse
import androidx.credentials.GetPasswordOption
import androidx.credentials.PasswordCredential
import androidx.credentials.exceptions.GetCredentialCancellationException
import androidx.credentials.exceptions.GetCredentialException
import androidx.credentials.exceptions.GetCredentialUnknownException
import androidx.credentials.exceptions.NoCredentialException
import androidx.credentials.provider.PendingIntentHandler
import com.arsslensoft.klavidor.R
import com.arsslensoft.klavidor.autofill.AppLinks
import com.arsslensoft.klavidor.autofill.AutofillStore
import com.arsslensoft.klavidor.autofill.AutofillUnlockActivity
import com.arsslensoft.klavidor.autofill.KemlockAutofillService
import com.arsslensoft.klavidor.autofill.KeyInvalidatedException
import com.arsslensoft.klavidor.autofill.LinkedCode
import com.arsslensoft.klavidor.autofill.Matching
import com.arsslensoft.klavidor.autofill.Target
import com.arsslensoft.klavidor.passkeys.Caller
import com.arsslensoft.klavidor.passkeys.CallingApps
import com.arsslensoft.klavidor.passkeys.PasskeyActivity
import javax.crypto.Cipher

/**
 * Signs in with the login the person picked from Credential Manager: the caller is read again, the
 * person passes biometrics, the vault's copy is opened with the autofill key, and the login's
 * username and password go back, if it still belongs to the site or app that asked. Before
 * delivering the password, breached-site and phishing warnings are shown using the same helper as
 * [AutofillUnlockActivity]. A login with a linked code copies the code as autofill does. When
 * biometrics changed since the vault was last opened, nothing opens, and the screen says to open
 * Klavidor once.
 */
@RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
class PasswordGetActivity : PasskeyActivity() {
    private var invalidated = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState != null) return finish()
        val provider = PendingIntentHandler.retrieveProviderGetCredentialRequest(intent) ?: return finish()
        if (provider.credentialOptions.none { it is GetPasswordOption }) return fail(GetCredentialUnknownException("This entry signs in with a password"))
        val vault = intent.getStringExtra(EXTRA_VAULT) ?: return finish()
        val loginId = intent.getStringExtra(EXTRA_LOGIN) ?: return finish()
        val (browsers, _) = CallingApps.check(this)
        val caller = CallingApps.caller(provider.callingAppInfo, browsers)
        val target = (if (caller.packageName == packageName) null else PasswordCredentials.target(caller, browsers, KemlockAutofillService.isBrowser(this, caller.packageName)))
            ?: return fail(NoCredentialException("Klavidor has no password for this caller"))
        val autofill = AutofillStore(this)
        if (!autofill.isValid()) return invalidated()
        val label = (target as? Target.Web)?.host ?: KemlockAutofillService.appLabel(this, target)

        background({ autofill.decrypter() }) { result ->
            result.fold(
                onSuccess = { cipher ->
                    prompt(getString(R.string.passwords_cm_get_title), label, cipher) { authorized -> open(vault, loginId, target, caller, authorized) }
                },
                onFailure = { e -> if (e is KeyInvalidatedException) invalidated() else showMessage(getString(R.string.passwords_cm_open_failed)) },
            )
        }
    }

    private fun open(vault: String, loginId: String, target: Target, caller: Caller, authorized: Cipher) {
        val autofill = AutofillStore(this)
        background({
            val opened = autofill.open(authorized)
            val login = opened.logins.firstOrNull { it.vault == vault && it.id == loginId } ?: throw NoSuchElementException()
            // Still the site or app's own login: the entry was made before biometrics, and the vault may have changed since
            val linked = if (target is Target.App) {
                AppLinks.forContext(this).cached(caller, AppLinks.candidates(caller.packageName, opened.logins.flatMap { it.domains }))
            } else {
                emptySet()
            }
            val belongs = Matching.matching(target, listOf(login), opened.picks, { it.vault }, { it.id }, { it.domains }, linked).isNotEmpty()
            if (!belongs || login.password.isNullOrEmpty()) throw NoSuchElementException()
            val warnings = PasswordCredentials.warnings(target, opened.logins, opened.accounts, autofill.breachedSites())
            login to warnings
        }) { result ->
            result.fold(
                onSuccess = { (login, warnings) ->
                    val deliver = {
                        if (LinkedCode.copy(this, login, autofill.takes(login.vault))) {
                            Toast.makeText(applicationContext, R.string.autofill_code_copied, Toast.LENGTH_SHORT).show()
                        }
                        val data = Intent()
                        PendingIntentHandler.setGetCredentialResponse(data, GetCredentialResponse(PasswordCredential(login.username ?: login.name, login.password.orEmpty())))
                        setResult(Activity.RESULT_OK, data)
                        finish()
                    }
                    val finishDeliver: () -> Unit = {
                        // Android lets a copy through only from a window with focus, which the prompt has only just given back
                        if (login.totp == null || hasWindowFocus()) deliver() else window.decorView.postDelayed(deliver, FOCUS_WAIT_MS)
                    }
                    if (warnings.isEmpty()) {
                        finishDeliver()
                    } else {
                        AutofillUnlockActivity.showWarnings(this, (target as? Target.Web)?.host.orEmpty(), warnings, finishDeliver)
                    }
                },
                onFailure = { e ->
                    when (e) {
                        is KeyInvalidatedException -> invalidated()
                        is NoSuchElementException -> fail(NoCredentialException("Klavidor no longer holds this login for this caller"))
                        else -> showMessage(getString(R.string.passwords_cm_open_failed))
                    }
                },
            )
        }
    }

    /** Biometrics changed since the key was made: nothing sealed to it opens, so it all goes until the app writes it again. */
    private fun invalidated() {
        invalidated = true
        try {
            val autofill = AutofillStore(this)
            if (!autofill.isValid()) autofill.removeAll()
        } catch (_: Exception) {
            // Written again when the vault is next opened
        }
        showMessage(getString(R.string.passwords_cm_reopen))
    }

    override fun cancelled() = if (invalidated) fail(NoCredentialException("Open Klavidor once to use its passwords")) else fail(GetCredentialCancellationException("Cancelled"))

    private fun fail(error: GetCredentialException) {
        val data = Intent()
        PendingIntentHandler.setGetCredentialException(data, error)
        setResult(Activity.RESULT_OK, data)
        finish()
    }

    companion object {
        private const val EXTRA_LOGIN = "com.arsslensoft.klavidor.passwords.LOGIN"
        private const val FOCUS_WAIT_MS = 400L

        fun intent(context: Context, vault: String, login: String): Intent =
            Intent(context, PasswordGetActivity::class.java).putExtra(EXTRA_VAULT, vault).putExtra(EXTRA_LOGIN, login)
    }
}

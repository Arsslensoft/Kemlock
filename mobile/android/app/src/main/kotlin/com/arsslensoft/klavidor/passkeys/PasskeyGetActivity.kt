package com.arsslensoft.klavidor.passkeys

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import androidx.annotation.RequiresApi
import androidx.credentials.GetCredentialResponse
import androidx.credentials.GetPublicKeyCredentialOption
import androidx.credentials.PublicKeyCredential
import androidx.credentials.exceptions.GetCredentialCancellationException
import androidx.credentials.exceptions.GetCredentialException
import androidx.credentials.exceptions.GetCredentialUnknownException
import androidx.credentials.exceptions.NoCredentialException
import androidx.credentials.exceptions.domerrors.EncodingError
import androidx.credentials.exceptions.domerrors.SecurityError
import androidx.credentials.exceptions.publickeycredential.GetPublicKeyCredentialDomException
import androidx.credentials.provider.PendingIntentHandler
import com.arsslensoft.klavidor.R
import com.arsslensoft.klavidor.autofill.AutofillStore
import com.arsslensoft.klavidor.autofill.KeyInvalidatedException
import com.arsslensoft.klavidor.autofill.PasskeyEntry
import javax.crypto.Cipher

/**
 * Signs a sign-in with the passkey the person picked: the caller is checked again, the person
 * passes biometrics, the vault's copy and the provider's own records are opened with the autofill
 * key, and the passkey signs, if it is still there for this site and the request allows it. When
 * biometrics changed since the vault was last opened, nothing opens, and the screen says to open
 * Klavidor once.
 */
@RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
class PasskeyGetActivity : PasskeyActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState != null) return finish()
        reopenOnly = intent.getBooleanExtra(EXTRA_REOPEN, false)
        if (reopenOnly || !AutofillStore(this).isValid()) return invalidated()
        val provider = PendingIntentHandler.retrieveProviderGetCredentialRequest(intent) ?: return finish()
        val option = provider.credentialOptions.filterIsInstance<GetPublicKeyCredentialOption>().firstOrNull()
            ?: return fail(GetCredentialUnknownException("Klavidor signs in with passkeys only"))
        val vault = intent.getStringExtra(EXTRA_VAULT) ?: return finish()
        val credentialId = intent.getStringExtra(EXTRA_CREDENTIAL) ?: return finish()
        val options = try {
            RequestOptions.parse(option.requestJson)
        } catch (e: BadRequestException) {
            return fail(GetPublicKeyCredentialDomException(EncodingError(), e.message))
        }

        background({ CallingApps.verdict(this, provider.callingAppInfo, options.rpId) }) { result ->
            when (val decision = PasskeyMatching.decideGet(result)) {
                // Offline mode kept Klavidor from asking the site which apps are its own
                is PasskeyMatching.GetDecision.Offline -> showMessage(getString(R.string.passkeys_offline, decision.rpId))
                is PasskeyMatching.GetDecision.Refuse -> fail(GetPublicKeyCredentialDomException(SecurityError(), "Klavidor doesn't answer this caller for ${decision.rpId ?: "this site"}"))
                is PasskeyMatching.GetDecision.Allow -> prepareAndPrompt(vault, credentialId, decision.rpId, options, decision.origin, option.clientDataHash?.takeIf { provider.callingAppInfo.isOriginPopulated() })
            }
        }
    }

    private fun prepareAndPrompt(vault: String, credentialId: String, rpId: String, options: RequestOptions, origin: String, browsersHash: ByteArray?) {
        background({ AutofillStore(this).decrypter() }) { result ->
            result.fold(
                onSuccess = { cipher ->
                    prompt(getString(R.string.passkeys_get_title), rpId, cipher) { authorized ->
                        sign(vault, credentialId, rpId, options, origin, browsersHash, authorized)
                    }
                },
                onFailure = { e ->
                    if (e is KeyInvalidatedException) invalidated() else showMessage(getString(R.string.passkeys_open_failed))
                },
            )
        }
    }

    private fun sign(
        vault: String,
        credentialId: String,
        rpId: String,
        options: RequestOptions,
        origin: String,
        clientDataHash: ByteArray?,
        authorized: Cipher,
    ) {
        background({
            val passkey = find(vault, credentialId, rpId, options, authorized) ?: throw NoSuchElementException()
            PasskeyResponses.assertion(passkey, options.challenge, origin, clientDataHash)
        }) { result ->
            result.fold(
                onSuccess = { json ->
                    val data = Intent()
                    PendingIntentHandler.setGetCredentialResponse(data, GetCredentialResponse(PublicKeyCredential(json)))
                    setResult(Activity.RESULT_OK, data)
                    finish()
                },
                onFailure = { e ->
                    when (e) {
                        is KeyInvalidatedException -> invalidated()
                        is NoSuchElementException -> fail(NoCredentialException("Klavidor no longer holds this passkey"))
                        else -> showMessage(getString(R.string.passkeys_open_failed))
                    }
                },
            )
        }
    }

    /** The passkey, with its key, from the vault's copy or the provider's own records, if it is for [rpId] and allowed. */
    private fun find(vault: String, credentialId: String, rpId: String, options: RequestOptions, authorized: Cipher): PasskeyEntry? {
        val id = B64.fromUrl(credentialId)
        if (options.allowed.isNotEmpty() && options.allowed.none { it.contentEquals(id) }) return null
        val autofill = AutofillStore(this)
        val held = autofill.unlockDek(authorized).use { dek ->
            autofill.openPasskeys(vault, dek) + PasskeyStore(this).openCreated(vault) { dek.open(it) }
        }
        return held.firstOrNull {
            it.privateKey != null && it.rpId.equals(rpId, ignoreCase = true) && runCatching { B64.fromUrl(it.credentialId) }.getOrNull()?.contentEquals(id) == true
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
        showMessage(getString(R.string.passkeys_reopen))
    }

    private var invalidated = false

    /** Opened from the provider's "open Klavidor once" action rather than a passkey: closing goes back to the choice. */
    private var reopenOnly = false

    override fun cancelled() = when {
        reopenOnly -> finish()
        invalidated -> fail(NoCredentialException("Open Klavidor once to use its passkeys"))
        else -> fail(GetCredentialCancellationException("Cancelled"))
    }

    private fun fail(error: GetCredentialException) {
        val data = Intent()
        PendingIntentHandler.setGetCredentialException(data, error)
        setResult(Activity.RESULT_OK, data)
        finish()
    }

    companion object {
        private const val EXTRA_REOPEN = "com.arsslensoft.klavidor.passkeys.REOPEN"

        fun intent(context: Context, vault: String, credentialId: String): Intent =
            Intent(context, PasskeyGetActivity::class.java).putExtra(EXTRA_VAULT, vault).putExtra(EXTRA_CREDENTIAL, credentialId)

        /** The screen that says to open Klavidor once, for when biometrics changed since the copies were written. */
        fun reopenIntent(context: Context): Intent = Intent(context, PasskeyGetActivity::class.java).putExtra(EXTRA_REOPEN, true)
    }
}

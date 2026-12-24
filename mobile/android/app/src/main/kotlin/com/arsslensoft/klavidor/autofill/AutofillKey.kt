package com.arsslensoft.klavidor.autofill

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import androidx.annotation.RequiresApi
import com.arsslensoft.klavidor.passkeys.Inbox
import com.arsslensoft.klavidor.passkeys.P256
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.PublicKey
import java.security.SecureRandom
import java.security.spec.MGF1ParameterSpec
import java.security.spec.X509EncodedKeySpec
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.OAEPParameterSpec
import javax.crypto.spec.PSource
import javax.crypto.spec.SecretKeySpec

/** The key can't be used any more: biometrics were added or removed since it was made. */
class KeyInvalidatedException : Exception("The autofill key was invalidated")

/**
 * Pure-JVM ECIES envelope (ephemeral P-256 + HKDF-SHA-256 + AES-256-GCM) used to seal and open
 * autofill copies, picks and created passkeys under a single software DEK key pair whose private
 * scalar is wrapped once under the `CryptoObject`-bound Keystore key ([AutofillKey]).
 */
@RequiresApi(Build.VERSION_CODES.O)
object AutofillEnvelope {
    const val VERSION = 2
    private const val INFO = "kemlock-autofill-v2"
    private val random = SecureRandom()

    fun sealTo(publicPoint: ByteArray, plain: ByteArray): String {
        val ephemeral = P256.newKeyPair()
        val epk = P256.point(ephemeral.public)
        val nonce = ByteArray(12).also(random::nextBytes)
        val shared = P256.sharedSecret(ephemeral.private, publicPoint)
        val aes = try {
            Inbox.hkdf(shared, salt = epk + publicPoint, info = INFO.toByteArray(Charsets.UTF_8))
        } finally {
            shared.fill(0)
        }
        val ct = try {
            Cipher.getInstance("AES/GCM/NoPadding").run {
                init(Cipher.ENCRYPT_MODE, SecretKeySpec(aes, "AES"), GCMParameterSpec(128, nonce))
                doFinal(plain)
            }
        } finally {
            aes.fill(0)
        }
        val b64 = Base64.getEncoder()
        return JSONObject()
            .put("v", VERSION)
            .put("epk", b64.encodeToString(epk))
            .put("nonce", b64.encodeToString(nonce))
            .put("ct", b64.encodeToString(ct))
            .toString()
    }

    fun openWith(privateKey: PrivateKey, publicPoint: ByteArray, envelope: String): ByteArray {
        val o = JSONObject(envelope)
        if (o.optInt("v") != VERSION) throw UnsupportedFormatException("Envelope ${o.optInt("v")}")
        val b64 = Base64.getDecoder()
        val epk = b64.decode(o.getString("epk"))
        val nonce = b64.decode(o.getString("nonce"))
        val ct = b64.decode(o.getString("ct"))
        val shared = P256.sharedSecret(privateKey, epk)
        val aes = try {
            Inbox.hkdf(shared, salt = epk + publicPoint, info = INFO.toByteArray(Charsets.UTF_8))
        } finally {
            shared.fill(0)
        }
        return try {
            Cipher.getInstance("AES/GCM/NoPadding").run {
                init(Cipher.DECRYPT_MODE, SecretKeySpec(aes, "AES"), GCMParameterSpec(128, nonce))
                doFinal(ct)
            }
        } finally {
            aes.fill(0)
        }
    }
}

/**
 * The unlocked software P-256 DEK held briefly in memory after a single `CryptoObject`-bound
 * hardware unwrap. Zeroes its private key bytes on [close].
 */
@RequiresApi(Build.VERSION_CODES.O)
class AutofillDek(
    private val scalar: ByteArray,
    private val pkcs8: ByteArray,
    val publicPoint: ByteArray,
) : AutoCloseable {
    private val privateKey: PrivateKey = P256.privateKey(pkcs8)

    fun open(envelope: String): ByteArray = AutofillEnvelope.openWith(privateKey, publicPoint, envelope)

    fun seal(plain: ByteArray): String = AutofillEnvelope.sealTo(publicPoint, plain)

    override fun close() {
        scalar.fill(0)
        pkcs8.fill(0)
    }
}

/**
 * The key the autofill copy is protected by: an RSA-2048 OAEP key pair in the Android Keystore
 * (StrongBox where available, Android 11+ only) with **0-second** per-operation strong-biometric
 * authorization (`BiometricPrompt.CryptoObject`), invalidated whenever biometrics change.
 *
 * It wraps a single software P-256 DEK (`dek.wrap` / `dek.pub`):
 * - Sealing (`writeVault`, `remember`, `PasskeyStore.save`) uses `dek.pub` with no biometric prompt.
 * - Opening (`AutofillUnlockActivity`, `PasskeyGetActivity`) authorizes ONE hardware RSA decrypt
 *   via `BiometricPrompt.CryptoObject(decrypter())` to unwrap the DEK off the main thread, then
 *   decrypts every vault copy, pick and created passkey in pure software before zeroing the DEK.
 */
@RequiresApi(Build.VERSION_CODES.O)
object AutofillKey {
    private const val STORE = "AndroidKeyStore"
    private const val ALIAS = "kemlock_autofill_v2"
    private const val LEGACY_ALIAS = "kemlock_autofill"
    private const val DEK_PUB = "dek.pub"
    private const val DEK_WRAP = "dek.wrap"

    private const val RSA = "RSA/ECB/OAEPWithSHA-256AndMGF1Padding"
    private val oaep = OAEPParameterSpec("SHA-256", "MGF1", MGF1ParameterSpec.SHA1, PSource.PSpecified.DEFAULT)

    private fun keyStore(): KeyStore = KeyStore.getInstance(STORE).apply { load(null) }

    fun exists(): Boolean = keyStore().containsAlias(ALIAS)

    private fun dekPubFile(dir: File): File = File(dir, DEK_PUB)

    private fun dekWrapFile(dir: File): File = File(dir, DEK_WRAP)

    fun hasDek(dir: File): Boolean = dekPubFile(dir).exists() && dekWrapFile(dir).exists()

    /**
     * Whether the hardware key and its wrapped DEK are present and valid: false once biometrics
     * changed, if the key allows PIN or a positive auth validity window, or if the Keystore
     * refuses to describe the key (fail closed).
     */
    fun isValid(dir: File): Boolean {
        if (!exists() || !hasDek(dir) || !biometricOnly()) return false
        return try {
            Cipher.getInstance(RSA).init(Cipher.DECRYPT_MODE, privateKey(), oaep)
            true
        } catch (_: KeyPermanentlyInvalidatedException) {
            false
        } catch (_: GeneralSecurityException) {
            false
        }
    }

    /**
     * Whether the key opens with per-operation strong biometrics alone (no PIN, no time-bound
     * window). Fails closed (`false`) on [GeneralSecurityException].
     */
    private fun biometricOnly(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return false
        return try {
            val key = privateKey()
            val info = KeyFactory.getInstance(key.algorithm, STORE).getKeySpec(key, KeyInfo::class.java)
            info.userAuthenticationType == KeyProperties.AUTH_BIOMETRIC_STRONG &&
                info.userAuthenticationValidityDurationSeconds <= 0
        } catch (_: GeneralSecurityException) {
            false
        }
    }

    /** Makes the hardware key and a fresh DEK wrapped under its public half. */
    fun create(dir: File) {
        delete()
        try {
            generate(strongBox = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P)
        } catch (e: Exception) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && e is StrongBoxUnavailableException) generate(strongBox = false) else throw e
        }
        val pair = P256.newKeyPair()
        val pub = P256.point(pair.public)
        val scalar = P256.scalar(pair.private)
        val wrapped = try {
            val rsa = Cipher.getInstance(RSA)
            rsa.init(Cipher.ENCRYPT_MODE, publicKey(), oaep)
            rsa.doFinal(scalar)
        } finally {
            scalar.fill(0)
        }
        val b64 = Base64.getEncoder()
        dir.mkdirs()
        writeAtomically(dekPubFile(dir), b64.encodeToString(pub))
        writeAtomically(dekWrapFile(dir), b64.encodeToString(wrapped))
    }

    /** Deletes the current key and any legacy time-bound v1 key from the Keystore. */
    fun delete() {
        val store = keyStore()
        if (store.containsAlias(ALIAS)) store.deleteEntry(ALIAS)
        if (store.containsAlias(LEGACY_ALIAS)) store.deleteEntry(LEGACY_ALIAS)
    }

    private fun generate(strongBox: Boolean) {
        // Below Android 11 a key with a validity duration opens with the PIN too, and a fingerprint
        // added since doesn't invalidate it: never made there (values/autofill.xml)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) throw UnsupportedOperationException("Autofill needs Android 11")
        val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setKeySize(2048)
            .setDigests(KeyProperties.DIGEST_SHA256, KeyProperties.DIGEST_SHA1)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_RSA_OAEP)
            .setUserAuthenticationRequired(true)
            .setInvalidatedByBiometricEnrollment(true)
            // 0 seconds: every unwrap requires its own BiometricPrompt.CryptoObject
            .setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
        if (strongBox) spec.setIsStrongBoxBacked(true)
        KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_RSA, STORE).run {
            initialize(spec.build())
            generateKeyPair()
        }
    }

    private fun publicKey(): PublicKey {
        // Rebuilt outside the Keystore, so encrypting goes through the ordinary provider.
        val stored = keyStore().getCertificate(ALIAS).publicKey
        return KeyFactory.getInstance(stored.algorithm).generatePublic(X509EncodedKeySpec(stored.encoded))
    }

    private fun privateKey(): PrivateKey = keyStore().getKey(ALIAS, null) as PrivateKey

    /**
     * Initializes an RSA-OAEP decrypt cipher to pass to `BiometricPrompt.CryptoObject`. Throws
     * [KeyInvalidatedException] if biometrics changed since the key was created.
     */
    fun decrypter(): Cipher {
        val rsa = Cipher.getInstance(RSA)
        try {
            rsa.init(Cipher.DECRYPT_MODE, privateKey(), oaep)
        } catch (_: KeyPermanentlyInvalidatedException) {
            throw KeyInvalidatedException()
        }
        return rsa
    }

    /**
     * Unwraps the single DEK in [dir] using [authorizedCipher] from `BiometricPrompt.AuthenticationResult`.
     * Callers must close the returned [AutofillDek] to zero its private key bytes.
     */
    fun unlockDek(dir: File, authorizedCipher: Cipher): AutofillDek {
        val b64 = Base64.getDecoder()
        val pub = b64.decode(dekPubFile(dir).readText().trim())
        val wrapped = b64.decode(dekWrapFile(dir).readText().trim())
        val scalar = authorizedCipher.doFinal(wrapped)
        val pkcs8 = try {
            P256.pkcs8(scalar, pub)
        } catch (e: Exception) {
            scalar.fill(0)
            throw e
        }
        return AutofillDek(scalar, pkcs8, pub)
    }

    /** [plain] sealed to the DEK public key in [dir]; requires no biometric prompt. */
    fun seal(dir: File, plain: ByteArray): String {
        val pub = Base64.getDecoder().decode(dekPubFile(dir).readText().trim())
        return AutofillEnvelope.sealTo(pub, plain)
    }

    private fun writeAtomically(target: File, text: String) {
        val temp = File(target.parentFile, "${target.name}.tmp")
        temp.writeText(text)
        if (!temp.renameTo(target)) {
            temp.delete()
            throw IOException("Couldn't write ${target.name}")
        }
    }
}

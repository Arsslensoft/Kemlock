package com.arsslensoft.klavidor.passkeys

import android.os.Build
import androidx.annotation.RequiresApi
import com.arsslensoft.klavidor.autofill.PasskeyEntry
import org.json.JSONObject

/** What the provider offers for a request, worked out from the indexes before any biometrics. */
@RequiresApi(Build.VERSION_CODES.O)
object PasskeyMatching {
    /**
     * The passkeys of [entries] for exactly [rpId], never a subdomain or a parent of it, that
     * [allowed] takes when it names any, each credential once: a passkey the provider made that
     * the app has since taken in is in both the index and the provider's records.
     */
    fun matching(rpId: String, allowed: List<ByteArray>, entries: List<PasskeyEntry>): List<PasskeyEntry> {
        val rp = rpId.lowercase().trimEnd('.')
        val seen = HashSet<String>()
        return entries.filter { entry ->
            val id = try {
                B64.fromUrl(entry.credentialId)
            } catch (_: IllegalArgumentException) {
                return@filter false
            }
            entry.rpId.lowercase().trimEnd('.') == rp &&
                (allowed.isEmpty() || allowed.any { it.contentEquals(id) }) &&
                seen.add(B64.url(id))
        }
    }

    /**
     * The passkeys of [held] to offer for a sign-in request: calls [warm] first for every request
     * (matched or not), then reads only [cached] so listing never waits on the network or leaks
     * membership via timing. When no verdict is cached yet (`null`), matching entries are offered
     * anyway and [PasskeyGetActivity] verifies the caller before signing.
     */
    fun offer(
        allowed: List<ByteArray>,
        held: List<PasskeyEntry>,
        warm: () -> Unit,
        cached: () -> Pair<String?, Verdict?>,
    ): List<PasskeyEntry> {
        warm()
        val (rpId, verdict) = cached()
        if (rpId == null || (verdict != null && !verdict.offers)) return emptyList()
        return matching(rpId, allowed, held)
    }

    /** Convenience overload over [CallerCheck] for JVM tests and pure callers. */
    fun offer(
        caller: Caller,
        selfPackage: String,
        requestedRpId: String?,
        allowed: List<ByteArray>,
        held: List<PasskeyEntry>,
        check: CallerCheck,
    ): List<PasskeyEntry> = offer(
        allowed = allowed,
        held = held,
        warm = {
            if (caller.packageName != selfPackage) {
                val rpId = requestedRpId ?: caller.origin?.let(CallerCheck::hostOf)
                if (rpId != null) check.warm(caller, rpId)
            }
        },
        cached = {
            if (caller.packageName == selfPackage) {
                null to Verdict.Refused(Refusal.NOT_LISTED)
            } else {
                val rpId = requestedRpId ?: caller.origin?.let(CallerCheck::hostOf)
                if (rpId == null) null to Verdict.Refused(Refusal.BAD_RP_ID) else rpId to check.cached(caller, rpId)
            }
        },
    )

    /** What [PasskeyGetActivity] does after verifying the caller when the user picks an entry. */
    sealed class GetDecision {
        data class Allow(val rpId: String, val origin: String) : GetDecision()

        data class Offline(val rpId: String) : GetDecision()

        data class Refuse(val rpId: String?) : GetDecision()
    }

    /**
     * Decides whether the passkey selection screen may proceed with signing, failing closed on any
     * error, missing relying party, or unverified caller.
     */
    fun decideGet(result: Result<Pair<String?, Verdict>>): GetDecision {
        val (rpId, verdict) = result.getOrElse { return GetDecision.Refuse(null) }
        return when {
            rpId != null && verdict == Verdict.Refused(Refusal.OFFLINE) -> GetDecision.Offline(rpId)
            rpId != null && verdict is Verdict.Allowed -> GetDecision.Allow(rpId, verdict.origin)
            else -> GetDecision.Refuse(rpId)
        }
    }

    /** [vaults], the one used last first: by when the app last wrote its copy, then by id. */
    fun byLastUse(vaults: List<String>, lastUsed: (String) -> Long?): List<String> =
        vaults.sortedWith(compareByDescending<String> { lastUsed(it) ?: Long.MIN_VALUE }.thenBy { it })

    /** The storage key of [vault]'s config, as vault_registry.dart names it. */
    fun configKey(vault: String): String = if (vault == "main") "backmycodes_vault_config" else "backmycodes_vault_config::$vault"

    /** The name a vault's [config] gives it (vault_registry.dart's `vaultName`), or null for none. */
    fun vaultName(config: String?): String? = try {
        (JSONObject(config ?: return null).opt("name") as? String)?.takeIf { it.isNotBlank() }
    } catch (_: org.json.JSONException) {
        null
    }
}

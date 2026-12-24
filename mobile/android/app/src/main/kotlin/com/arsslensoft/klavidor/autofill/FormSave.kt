package com.arsslensoft.klavidor.autofill

import android.os.Build
import androidx.annotation.RequiresApi
import com.arsslensoft.klavidor.passkeys.B64
import com.arsslensoft.klavidor.passkeys.Inbox
import com.arsslensoft.klavidor.passkeys.Json
import com.arsslensoft.klavidor.passkeys.P256
import java.security.PrivateKey
import java.security.SecureRandom
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * What waits in a vault's inbox for the app (lib/features/autofill/form_inbox.dart's
 * `FormInboxRecord`): a card or an identity saved after a form was sent. [at] is epoch milliseconds.
 */
sealed class FormRecord {
    companion object {
        /** The [kind] of a card's inbox file. Here rather than in [FormInbox], which needs API 26. */
        const val CARD = "card"
        const val IDENTITY = "identity"
    }

    /** The outer `kind` of the inbox file, which says which HKDF info opens it: `card` or `identity`. */
    abstract val kind: String
    abstract val at: Long

    /** The record's JSON, keys in the order and bytes Dart's `toJson` gives. */
    abstract fun toJson(): String

    class Card(
        val id: String,
        val name: String,
        val cardholder: String?,
        val number: String,
        val expMonth: Int?,
        val expYear: Int?,
        val code: String?,
        override val at: Long,
    ) : FormRecord() {
        override val kind: String get() = CARD

        override fun toJson(): String = Json.write(
            linkedMapOf(
                "kind" to "card",
                "id" to id,
                "name" to name,
                "cardholder" to cardholder,
                "number" to number,
                "expMonth" to expMonth,
                "expYear" to expYear,
                "code" to code,
                "at" to at,
            ),
        )

        // Never the number or the code, should a record end up in a log.
        override fun toString() = "FormRecord.Card($id, $name)"
    }

    class Identity(
        val id: String,
        val name: String,
        val title: String?,
        val givenName: String?,
        val middleName: String?,
        val familyName: String?,
        val company: String?,
        val email: String?,
        val phone: String?,
        val birthDate: String?,
        val lines: List<String>,
        val city: String?,
        val region: String?,
        val postalCode: String?,
        val country: String?,
        override val at: Long,
    ) : FormRecord() {
        override val kind: String get() = IDENTITY

        override fun toJson(): String = Json.write(
            linkedMapOf(
                "kind" to "identity",
                "id" to id,
                "name" to name,
                "title" to title,
                "givenName" to givenName,
                "middleName" to middleName,
                "familyName" to familyName,
                "company" to company,
                "email" to email,
                "phone" to phone,
                "birthDate" to birthDate,
                "address" to linkedMapOf("lines" to lines.takeIf { it.isNotEmpty() }, "city" to city, "region" to region, "postalCode" to postalCode, "country" to country)
                    .takeIf { m -> m.values.any { it != null } },
                "at" to at,
            ),
        )

        // Never the details, should a record end up in a log.
        override fun toString() = "FormRecord.Identity($id, $name)"
    }
}

/**
 * The card and identity files of a vault's inbox, beside its passkey and login files, sealed to
 * the same inbox key with an HKDF info of their own, so no two kinds share a key:
 *
 * ```text
 * {"v": 1, "kind": "card" | "identity", "epk": base64(ephemeral public point, 65 bytes),
 *  "nonce": base64(12 bytes), "ct": base64(AES-256-GCM ciphertext || tag)}
 * key = HKDF-SHA-256(ikm = ECDH(ephemeral, inbox key), salt = epk || inbox public point,
 *                    info = "kemlock-card-inbox-v1" | "kemlock-identity-inbox-v1", 32 bytes)
 * plaintext = the record's JSON, see [FormRecord]
 * ```
 *
 * A version of the app from before cards and identities tries such a file as a passkey, fails,
 * and leaves it where it is.
 */
@RequiresApi(Build.VERSION_CODES.O)
object FormInbox {
    const val CARD = FormRecord.CARD
    const val IDENTITY = FormRecord.IDENTITY
    const val CARD_INFO = "kemlock-card-inbox-v1"
    const val IDENTITY_INFO = "kemlock-identity-inbox-v1"
    private const val VERSION = 1

    private val random = SecureRandom()

    fun info(kind: String): String = when (kind) {
        CARD -> CARD_INFO
        IDENTITY -> IDENTITY_INFO
        else -> throw IllegalArgumentException("Not a form kind: $kind")
    }

    /** A new file's name, `card-<uuid>.json` or `identity-<uuid>.json`. */
    fun fileName(kind: String): String = "$kind-${UUID.randomUUID()}.json"

    /** [record] sealed to the inbox key whose public point is [recipient]; the ephemeral key and the nonce are fresh unless given. */
    fun seal(record: FormRecord, recipient: ByteArray, ephemeral: Pair<PrivateKey, ByteArray>? = null, nonce: ByteArray? = null): String {
        val (ephemeralKey, epk) = ephemeral ?: P256.newKeyPair().let { it.private to P256.point(it.public) }
        val iv = nonce ?: ByteArray(12).also(random::nextBytes)
        require(iv.size == 12) { "The nonce is 12 bytes" }
        val key = Inbox.hkdf(P256.sharedSecret(ephemeralKey, recipient), salt = epk + recipient, info = info(record.kind).toByteArray(Charsets.UTF_8))
        val ct = try {
            Cipher.getInstance("AES/GCM/NoPadding").run {
                init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, iv))
                doFinal(record.toJson().toByteArray(Charsets.UTF_8))
            }
        } finally {
            key.fill(0)
        }
        return Json.write(linkedMapOf("v" to VERSION, "kind" to record.kind, "epk" to B64.encode(epk), "nonce" to B64.encode(iv), "ct" to B64.encode(ct)))
    }
}

/**
 * What a sent form saves: the card or identity its fields hold, read from the form as it was
 * sent. A card needs a number that passes the Luhn check; an identity needs two kinds of detail,
 * so a form that asks for one thing (a postcode of a shop's search) saves nothing. Free of Android
 * classes, so the JVM tests feed it hand-built structures.
 */
object FormSave {
    /** The card of the form, or null when its number is missing or isn't a card number. */
    fun <T> card(roots: List<FieldNode<T>>, fields: List<Pair<T, FormKind>>, id: String, name: (lastFour: String) -> String, at: Long): FormRecord.Card? {
        val values = valuesOf(roots)
        fun of(kind: FormKind): String? = fields.firstOrNull { it.second == kind }?.let { values[it.first] }?.trim()?.takeIf { it.isNotEmpty() }
        val number = of(FormKind.CARD_NUMBER)?.filter { it.isDigit() }?.takeIf { it.length in 12..19 && luhn(it) } ?: return null
        var (month, year) = of(FormKind.CARD_EXPIRY)?.let(::expiry) ?: (null to null)
        of(FormKind.CARD_EXPIRY_MONTH)?.let { text -> Regex("\\d{1,2}").find(text)?.value?.toIntOrNull()?.takeIf { it in 1..12 }?.let { month = it } }
        of(FormKind.CARD_EXPIRY_YEAR)?.let { text -> Regex("\\d{2,4}").find(text)?.value?.toIntOrNull()?.let(::year4)?.let { year = it } }
        val code = of(FormKind.CARD_CVV)?.filter { it.isDigit() }?.takeIf { it.length in 3..4 }
        return FormRecord.Card(id, name(number.takeLast(4)), of(FormKind.CARD_HOLDER), number, month, year, code, at)
    }

    /** The identity of the form, or null when it holds fewer than two kinds of detail. */
    fun <T> identity(roots: List<FieldNode<T>>, fields: List<Pair<T, FormKind>>, id: String, fallbackName: String, at: Long): FormRecord.Identity? {
        val values = valuesOf(roots)
        fun of(kind: FormKind): String? = fields.firstOrNull { it.second == kind }?.let { values[it.first] }?.trim()?.takeIf { it.isNotEmpty() }
        var given = of(FormKind.NAME_GIVEN)
        var family = of(FormKind.NAME_FAMILY)
        val middle = of(FormKind.NAME_MIDDLE)
        // One field for the whole name: the last word is the family name
        of(FormKind.NAME_FULL)?.takeIf { given == null && family == null }?.let { full ->
            val cut = full.lastIndexOf(' ')
            if (cut > 0) {
                given = full.substring(0, cut).trim()
                family = full.substring(cut + 1).trim()
            } else {
                given = full
            }
        }
        val lines = listOfNotNull(of(FormKind.ADDRESS_LINE1), of(FormKind.ADDRESS_LINE2), of(FormKind.ADDRESS_LINE3)).ifEmpty { listOfNotNull(of(FormKind.ADDRESS_STREET)) }
        val birth = birthDate(of(FormKind.BIRTH_DATE), of(FormKind.BIRTH_DAY), of(FormKind.BIRTH_MONTH), of(FormKind.BIRTH_YEAR))
        val record = FormRecord.Identity(
            id = id,
            name = listOfNotNull(given, middle, family).joinToString(" ").ifEmpty { of(FormKind.EMAIL) ?: fallbackName },
            title = of(FormKind.NAME_PREFIX),
            givenName = given,
            middleName = middle,
            familyName = family,
            company = of(FormKind.COMPANY),
            email = of(FormKind.EMAIL),
            phone = of(FormKind.PHONE),
            birthDate = birth,
            lines = lines,
            city = of(FormKind.CITY),
            region = of(FormKind.REGION),
            postalCode = of(FormKind.POSTAL_CODE),
            country = of(FormKind.COUNTRY),
            at = at,
        )
        val details = listOfNotNull(
            given ?: family, middle, record.title, record.company, record.email, record.phone, birth, lines.firstOrNull(),
            record.city, record.region, record.postalCode, record.country,
        )
        return record.takeIf { details.size >= 2 }
    }

    /** Whether [digits] pass the Luhn check every card number does. */
    fun luhn(digits: String): Boolean {
        var sum = 0
        for ((i, c) in digits.reversed().withIndex()) {
            var d = c - '0'
            if (i % 2 == 1) {
                d *= 2
                if (d > 9) d -= 9
            }
            sum += d
        }
        return digits.isNotEmpty() && sum % 10 == 0
    }

    /** A month and a year from `05/29`, `5/2029`, `05-29`, `0529` or `052029`. */
    fun expiry(text: String): Pair<Int?, Int?> {
        val parts = text.trim().split(Regex("[\\s/.\\-]+")).filter { it.isNotEmpty() }
        if (parts.any { p -> p.any { !it.isDigit() } }) return null to null
        fun month(value: Int?) = value?.takeIf { it in 1..12 }
        return when {
            parts.size == 1 && parts[0].length == 4 -> month(parts[0].substring(0, 2).toInt()) to year4(parts[0].substring(2).toInt())
            parts.size == 1 && parts[0].length == 6 -> month(parts[0].substring(0, 2).toInt()) to year4(parts[0].substring(2).toInt())
            parts.size == 2 -> month(parts[0].toIntOrNull()) to year4(parts[1].toIntOrNull() ?: -1)
            else -> null to null
        }
    }

    /** A year from two digits (29 is 2029) or four; null for anything else. */
    fun year4(year: Int): Int? = when (year) {
        in 0..99 -> 2000 + year
        in 1000..9999 -> year
        else -> null
    }

    /** `yyyy-mm-dd` from a date field, or from a day, a month and a year; null when they don't make one. */
    fun birthDate(full: String?, day: String?, month: String?, year: String?): String? {
        fun iso(y: Int, m: Int, d: Int) = if (y in 1000..9999 && m in 1..12 && d in 1..31) "%04d-%02d-%02d".format(y, m, d) else null
        if (full != null) {
            Regex("^(\\d{4})-(\\d{1,2})-(\\d{1,2})$").find(full)?.destructured?.let { (y, m, d) -> return iso(y.toInt(), m.toInt(), d.toInt()) }
            Regex("^(\\d{1,2})[/.\\-](\\d{1,2})[/.\\-](\\d{4})$").find(full)?.destructured?.let { (a, b, y) ->
                // Day first, as the forms of most countries ask, unless the second number can't be a month
                val first = a.toInt()
                val second = b.toInt()
                return if (second > 12 && first <= 12) iso(y.toInt(), first, second) else iso(y.toInt(), second, first)
            }
            return null
        }
        val d = day?.let { Regex("\\d{1,2}").find(it)?.value?.toIntOrNull() }
        val m = month?.let { Regex("\\d{1,2}").find(it)?.value?.toIntOrNull() }
        val y = year?.let { Regex("\\d{2,4}").find(it)?.value?.toIntOrNull() }?.let { if (it < 100) null else it }
        return if (d != null && m != null && y != null) iso(y, m, d) else null
    }

    private fun <T> valuesOf(roots: List<FieldNode<T>>): Map<T, String> {
        val values = HashMap<T, String>()
        fun visit(node: FieldNode<T>) {
            val id = node.id
            val value = node.value
            if (id != null && value != null) values[id] = value
            node.children.forEach(::visit)
        }
        roots.forEach(::visit)
        return values
    }
}

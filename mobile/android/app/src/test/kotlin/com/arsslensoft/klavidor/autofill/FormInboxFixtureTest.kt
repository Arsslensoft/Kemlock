package com.arsslensoft.klavidor.autofill

import com.arsslensoft.klavidor.passkeys.B64
import com.arsslensoft.klavidor.passkeys.Inbox
import com.arsslensoft.klavidor.passkeys.P256
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

private fun formHex(text: String) = ByteArray(text.length / 2) { text.substring(it * 2, it * 2 + 2).toInt(16).toByte() }

/** A record of test/fixtures/passkeys/forms.json, as Kotlin builds it. */
private fun formRecordOf(o: JSONObject): FormRecord {
    fun optional(key: String): String? = (o.opt(key) as? String)?.ifEmpty { null }
    fun number(key: String): Int? = if (o.has(key)) o.getInt(key) else null
    return when (o.getString("kind")) {
        "card" -> FormRecord.Card(
            id = o.getString("id"),
            name = o.getString("name"),
            cardholder = optional("cardholder"),
            number = o.getString("number"),
            expMonth = number("expMonth"),
            expYear = number("expYear"),
            code = optional("code"),
            at = o.getLong("at"),
        )
        else -> {
            val address = o.optJSONObject("address")
            val lines: JSONArray? = address?.optJSONArray("lines")
            FormRecord.Identity(
                id = o.getString("id"),
                name = o.getString("name"),
                title = optional("title"),
                givenName = optional("givenName"),
                middleName = optional("middleName"),
                familyName = optional("familyName"),
                company = optional("company"),
                email = optional("email"),
                phone = optional("phone"),
                birthDate = optional("birthDate"),
                lines = lines?.let { l -> (0 until l.length()).map { l.getString(it) } }.orEmpty(),
                city = address?.optString("city")?.ifEmpty { null },
                region = address?.optString("region")?.ifEmpty { null },
                postalCode = address?.optString("postalCode")?.ifEmpty { null },
                country = address?.optString("country")?.ifEmpty { null },
                at = o.getLong("at"),
            )
        }
    }
}

/**
 * The card and identity files of test/fixtures/passkeys/forms.json, which an independent
 * implementation of the format sealed with the inbox key and ephemeral key of passkeys.json: Kotlin
 * seals each record to the same bytes, and opens each file to the same record, as Dart does.
 */
class FormInboxFixtureTest {
    private val passkeys = JSONObject(fixture("passkeys/passkeys.json").readText()).getJSONObject("inbox")
    private val inboxKey = passkeys.getJSONObject("key")
    private val ephemeral = passkeys.getJSONObject("ephemeral")
    private val recipient = B64.decode(inboxKey.getString("point"))
    private val cases = JSONObject(fixture("passkeys/forms.json").readText()).getJSONArray("cases")

    private fun open(file: String): String {
        val o = JSONObject(file)
        val epk = B64.decode(o.getString("epk"))
        val shared = P256.sharedSecret(P256.privateKey(B64.decode(inboxKey.getString("privateKey"))), epk)
        val key = Inbox.hkdf(shared, salt = epk + recipient, info = FormInbox.info(o.getString("kind")).toByteArray())
        return Cipher.getInstance("AES/GCM/NoPadding").run {
            init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, B64.decode(o.getString("nonce"))))
            String(doFinal(B64.decode(o.getString("ct"))))
        }
    }

    @Test
    fun sealsEveryRecordToTheFileTheFixtureHolds() {
        val key = P256.privateKey(B64.decode(ephemeral.getString("privateKey"))) to B64.decode(ephemeral.getString("point"))
        assertEquals(3, cases.length())
        for (i in 0 until cases.length()) {
            val case = cases.getJSONObject(i)
            val sealed = FormInbox.seal(formRecordOf(case.getJSONObject("record")), recipient, key, formHex(case.getString("nonce")))
            assertEquals(case.getString("name"), case.getString("file"), sealed)
        }
    }

    @Test
    fun opensEveryFileToTheRecordInItsFixedOrder() {
        for (i in 0 until cases.length()) {
            val case = cases.getJSONObject(i)
            val record = formRecordOf(case.getJSONObject("record"))
            assertEquals(case.getString("name"), record.toJson(), open(case.getString("file")))
        }
    }
}

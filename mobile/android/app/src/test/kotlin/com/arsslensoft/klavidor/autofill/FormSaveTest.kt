package com.arsslensoft.klavidor.autofill

import com.arsslensoft.klavidor.passkeys.B64
import com.arsslensoft.klavidor.passkeys.Inbox
import com.arsslensoft.klavidor.passkeys.P256
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

private data class SentNode(
    override val id: String? = null,
    override val value: String? = null,
    override val children: List<FieldNode<String>> = emptyList(),
) : FieldNode<String> {
    override val autofillHints: List<String> get() = emptyList()
    override val htmlTag: String? get() = null
    override val htmlAttributes: Map<String, String> get() = emptyMap()
    override val idEntry: String? get() = null
    override val hint: String? get() = null
    override val contentDescription: String? get() = null
    override val inputType: Int get() = 1
    override val maxLength: Int get() = -1
    override val visible: Boolean get() = true
    override val isText: Boolean get() = true
    override val focused: Boolean get() = false
    override val webDomain: String? get() = null
    override val webScheme: String? get() = null
}

private fun sent(vararg values: Pair<String, String>) = listOf(SentNode(children = values.map { (id, value) -> SentNode(id, value) }))

class FormSaveTest {
    private fun card(vararg values: Pair<String, String>, fields: List<Pair<String, FormKind>>) =
        FormSave.card(sent(*values), fields, "id1", { "Card •••• $it" }, 99L)

    @Test
    fun savesTheCardOfASentForm() {
        val record = card(
            "n" to "4111 1111 1111 1111", "h" to " Ada Lovelace ", "e" to "05/29", "c" to "123",
            fields = listOf("n" to FormKind.CARD_NUMBER, "h" to FormKind.CARD_HOLDER, "e" to FormKind.CARD_EXPIRY, "c" to FormKind.CARD_CVV),
        )!!
        assertEquals("""{"kind":"card","id":"id1","name":"Card •••• 1111","cardholder":"Ada Lovelace","number":"4111111111111111","expMonth":5,"expYear":2029,"code":"123","at":99}""", record.toJson())
        assertFalse(record.toString().contains("4111"))
    }

    @Test
    fun savesAMonthAndYearInTheirOwnFields() {
        val record = card(
            "n" to "378282246310005", "m" to "11", "y" to "2031",
            fields = listOf("n" to FormKind.CARD_NUMBER, "m" to FormKind.CARD_EXPIRY_MONTH, "y" to FormKind.CARD_EXPIRY_YEAR),
        )!!
        assertEquals(11, record.expMonth)
        assertEquals(2031, record.expYear)
        assertNull(record.code)
        assertNull(record.cardholder)
    }

    @Test
    fun savesNothingForANumberThatIsNoCardNumber() {
        assertNull(card("n" to "4111 1111 1111 1112", fields = listOf("n" to FormKind.CARD_NUMBER)))
        assertNull(card("n" to "1234", fields = listOf("n" to FormKind.CARD_NUMBER)))
        assertNull(card("n" to "", fields = listOf("n" to FormKind.CARD_NUMBER)))
        assertNull(card("h" to "Ada", fields = listOf("h" to FormKind.CARD_HOLDER)))
        assertTrue(FormSave.luhn("4111111111111111"))
        assertFalse(FormSave.luhn(""))
    }

    @Test
    fun readsExpiriesAsPeopleTypeThem() {
        assertEquals(5 to 2029, FormSave.expiry("05/29"))
        assertEquals(5 to 2029, FormSave.expiry("5/2029"))
        assertEquals(5 to 2029, FormSave.expiry("05 - 29"))
        assertEquals(5 to 2029, FormSave.expiry("0529"))
        assertEquals(5 to 2029, FormSave.expiry("052029"))
        assertEquals(null, FormSave.expiry("13/29").first)
        assertEquals(null to null, FormSave.expiry("soon"))
    }

    @Test
    fun savesTheIdentityOfASentForm() {
        val record = FormSave.identity(
            sent("g" to "Ada", "f" to "Lovelace", "e" to "ada@example.org", "a" to "12 rue de la Paix", "c" to "Paris", "z" to "75002", "k" to "France", "b" to "10/12/1815"),
            listOf(
                "g" to FormKind.NAME_GIVEN, "f" to FormKind.NAME_FAMILY, "e" to FormKind.EMAIL, "a" to FormKind.ADDRESS_LINE1,
                "c" to FormKind.CITY, "z" to FormKind.POSTAL_CODE, "k" to FormKind.COUNTRY, "b" to FormKind.BIRTH_DATE,
            ),
            "id2", "shop.example", 7L,
        )!!
        assertEquals(
            """{"kind":"identity","id":"id2","name":"Ada Lovelace","givenName":"Ada","familyName":"Lovelace","email":"ada@example.org","birthDate":"1815-12-10",""" +
                """"address":{"lines":["12 rue de la Paix"],"city":"Paris","postalCode":"75002","country":"France"},"at":7}""",
            record.toJson(),
        )
    }

    @Test
    fun splitsAFullNameAtItsLastWord() {
        val record = FormSave.identity(
            sent("n" to "Ada Augusta Lovelace", "p" to "+33 1 23 45 67 89"),
            listOf("n" to FormKind.NAME_FULL, "p" to FormKind.PHONE),
            "id3", "x", 1L,
        )!!
        assertEquals("Ada Augusta", record.givenName)
        assertEquals("Lovelace", record.familyName)
        assertEquals("Ada Augusta Lovelace", record.name)
    }

    @Test
    fun aFormOfOneDetailSavesNoIdentity() {
        assertNull(FormSave.identity(sent("z" to "75002"), listOf("z" to FormKind.POSTAL_CODE), "i", "x", 1L))
        assertNull(FormSave.identity(sent("e" to "  "), listOf("e" to FormKind.EMAIL), "i", "x", 1L))
    }

    @Test
    fun readsABirthdayFromOneFieldOrThree() {
        assertEquals("1815-12-10", FormSave.birthDate("1815-12-10", null, null, null))
        assertEquals("1815-12-10", FormSave.birthDate("10/12/1815", null, null, null))
        // 12 can't be a day-first month's neighbour: 31/12 is day first, 12/31 month first
        assertEquals("1815-12-31", FormSave.birthDate("12/31/1815", null, null, null))
        assertEquals("1815-12-31", FormSave.birthDate("31-12-1815", null, null, null))
        assertEquals("1815-12-10", FormSave.birthDate(null, "10", "12", "1815"))
        assertNull(FormSave.birthDate(null, "10", "12", null))
        assertNull(FormSave.birthDate("long ago", null, null, null))
        assertNull(FormSave.birthDate("32/13/1815", null, null, null))
    }

    @Test
    fun sealsToTheInboxKeyUnderAnInfoOfItsOwn() {
        val pair = P256.newKeyPair()
        val recipient = P256.point(pair.public)
        val record = FormRecord.Card("c1", "Visa •••• 1111", null, "4111111111111111", 5, 2029, null, 5L)
        val file = FormInbox.seal(record, recipient)
        val o = JSONObject(file)
        assertEquals(1, o.getInt("v"))
        assertEquals("card", o.getString("kind"))
        fun open(info: String): String {
            val epk = B64.decode(o.getString("epk"))
            val key = Inbox.hkdf(P256.sharedSecret(pair.private, epk), salt = epk + recipient, info = info.toByteArray())
            return Cipher.getInstance("AES/GCM/NoPadding").run {
                init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, B64.decode(o.getString("nonce"))))
                String(doFinal(B64.decode(o.getString("ct"))))
            }
        }
        assertEquals(record.toJson(), open(FormInbox.CARD_INFO))
        // Not under the passkey's, the login's or the identity's key
        for (other in listOf(FormInbox.IDENTITY_INFO, "kemlock-login-inbox-v1", Inbox.INFO)) {
            try {
                open(other)
                throw AssertionError("opened under $other")
            } catch (_: javax.crypto.AEADBadTagException) {
                // As it should
            }
        }
        // Sealed afresh each time
        assertFalse(file == FormInbox.seal(record, recipient))
        assertTrue(Regex("^card-[0-9a-f-]{36}\\.json$").matches(FormInbox.fileName("card")))
    }
}

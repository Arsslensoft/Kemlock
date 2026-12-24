package com.arsslensoft.klavidor.autofill

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FormEntriesTest {
    private val copy = """
        {"v":1,"vault":"main","accounts":[],
         "cards":[
           {"id":"c1","name":"Everyday Visa","cardholder":"Ada Lovelace","number":"4111111111111111","brand":"Visa","expMonth":5,"expYear":2029,"code":"123"},
           {"id":"c2","name":"Old","number":"378282246310005","expMonth":13},
           {"name":"No id","number":"1"}
         ],
         "identities":[
           {"id":"i1","name":"Me","givenName":"Ada","familyName":"Lovelace","email":"ada@example.org","birthDate":"1815-12-10",
            "address":{"lines":["12 rue de la Paix","","B"],"city":"Paris","postalCode":"75002","country":"FR"}},
           {"id":"i2","name":"Bare"}
         ]}
    """.trimIndent()

    @Test
    fun readsTheCardsOfACopy() {
        val cards = FormFormat.parseCards(copy)
        assertEquals(listOf("c1", "c2"), cards.map { it.id })
        val visa = cards.first()
        assertEquals("main", visa.vault)
        assertEquals("4111111111111111", visa.number)
        assertEquals("1111", visa.lastFour)
        assertEquals("Visa •••• 1111", visa.masked)
        assertEquals(5, visa.expMonth)
        assertEquals(2029, visa.expYear)
        assertEquals("123", visa.code)
        // A month out of range is none, not a copy refused
        assertNull(cards[1].expMonth)
        assertNull(cards[1].expYear)
    }

    @Test
    fun readsTheCardsOfAnIndexWithoutNumbers() {
        val index = """{"v":1,"vault":"main","accounts":[],"cards":[{"id":"c1","name":"Everyday Visa","brand":"Visa","lastFour":"1111"}]}"""
        val card = FormFormat.parseCards(index).single()
        assertNull(card.number)
        assertNull(card.code)
        assertEquals("1111", card.lastFour)
        assertEquals("Visa •••• 1111", card.masked)
    }

    @Test
    fun aCardNeverShowsItsNumberInALog() {
        val text = FormFormat.parseCards(copy).first().toString()
        assertFalse(text.contains("4111"))
        assertFalse(text.contains("123"))
    }

    @Test
    fun readsTheIdentitiesOfACopy() {
        val identities = FormFormat.parseIdentities(copy)
        assertEquals(listOf("i1", "i2"), identities.map { it.id })
        val me = identities.first()
        assertEquals("Ada Lovelace", me.fullName)
        assertEquals("ada@example.org", me.email)
        assertEquals(listOf("12 rue de la Paix", "B"), me.address?.lines)
        assertEquals("Paris", me.address?.city)
        assertEquals("FR", me.address?.country)
        assertNull(identities[1].address)
        assertNull(identities[1].fullName)
    }

    @Test
    fun aCopyWithoutThemHoldsNone() {
        val old = """{"v":1,"vault":"main","accounts":[]}"""
        assertTrue(FormFormat.parseCards(old).isEmpty())
        assertTrue(FormFormat.parseIdentities(old).isEmpty())
        assertFalse(FormFormat.holdsCards(old))
        assertFalse(FormFormat.holdsIdentities(old))
        assertTrue(FormFormat.holdsCards(copy))
        assertTrue(FormFormat.holdsIdentities(copy))
    }

    @Test(expected = UnsupportedFormatException::class)
    fun refusesACopyOfAnotherVersion() {
        FormFormat.parseCards(copy.replace("\"v\":1", "\"v\":2"))
    }

    @Test
    fun anIndexOfAnotherVersionHoldsNone() {
        assertFalse(FormFormat.holdsCards(copy.replace("\"v\":1", "\"v\":2")))
    }

    @Test
    fun readsTheLinkedCodeOfALogin() {
        val login = """
            {"v":1,"vault":"main","accounts":[],"logins":[
              {"id":"l1","name":"GitHub","username":"ada","password":"pw","domains":["github.com"],
               "totp":{"id":"a1","issuer":"GitHub","label":"ada","kind":"totp","algorithm":"SHA1","digits":6,"period":30,"key":"SGVsbG8h3q2+7w=="}},
              {"id":"l2","name":"Odd","domains":[],"totp":{"kind":"hotp","algorithm":"SHA1","digits":6,"period":30,"key":"AQID"}},
              {"id":"l3","name":"Plain","domains":[]}
            ]}
        """.trimIndent()
        val logins = CopyFormat.parseLogins(login)
        assertEquals("a1", logins[0].totp?.id)
        assertEquals(6, logins[0].totp?.digits)
        assertNull(logins[1].totp)
        assertNull(logins[2].totp)
        assertFalse(logins[0].toString().contains("pw"))
    }

    @Test
    fun takesKeepTheNewSettingsAndDefaultToCopyingTheCode() {
        val takes = VaultTakes(passkeys = true, forms = true, copyCode = false, clearSeconds = 0)
        assertEquals(takes, VaultTakes.parse(takes.toJson()))
        // A file from before the settings copies the code for 30 seconds
        val old = VaultTakes.parse("""{"v":1,"passkeys":false,"logins":true,"suggest":true}""")!!
        assertTrue(old.copyCode)
        assertEquals(30, old.clearSeconds)
        assertFalse(old.forms)
        assertEquals(VaultTakes(logins = true, suggest = true, copyCode = false, clearSeconds = 60), VaultTakes.fromMap(mapOf("logins" to true, "suggest" to true, "copyCode" to false, "clearSeconds" to 60)))
    }
}

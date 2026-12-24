package com.arsslensoft.klavidor.autofill

import org.junit.Assert.assertNull
import org.junit.Assert.assertEquals
import org.junit.Test

private fun login(username: String? = null, password: String? = null, news: List<String> = emptyList(), focused: LoginRole? = null) =
    LoginFields(username, password, news, null, focused)

private fun code(vararg ids: String) = FoundFields(ids.map { CodeField(it, null) }, null)

private fun form(vararg kinds: FormKind, focused: FormKind? = null) =
    FoundForm(kinds.mapIndexed { i, kind -> FormField("f$i", kind, explicit = true) }, null, null, focused)

class FillChoiceTest {
    @Test
    fun aContactFormWithAnEmailIsNoLogin() {
        val contact = form(FormKind.NAME_FULL, FormKind.EMAIL, FormKind.PHONE)
        // The email counts as a login's username, but there is no password and the form holds more
        assertEquals(Fill.FORM, FillChoice.choose(login(username = "e"), code(), null, contact))
        assertEquals(Fill.FORM, FillChoice.choose(login(username = "e", focused = LoginRole.USERNAME), code(), null, contact))
        // A checkout's address form too
        assertEquals(Fill.FORM, FillChoice.choose(login(username = "e"), code(), null, form(FormKind.EMAIL, FormKind.ADDRESS_LINE1, FormKind.CITY)))
    }

    @Test
    fun aLoginPageKeepsItsLogin() {
        val withPassword = login(username = "e", password = "p", focused = LoginRole.USERNAME)
        assertEquals(Fill.LOGIN, FillChoice.choose(withPassword, code(), null, form(FormKind.EMAIL, FormKind.NAME_FULL, focused = FormKind.EMAIL)))
        // A first page that asks for the email alone is a login still
        assertEquals(Fill.LOGIN, FillChoice.choose(login(username = "e", focused = LoginRole.USERNAME), code(), null, form(FormKind.EMAIL, focused = FormKind.EMAIL)))
        assertEquals(Fill.LOGIN, FillChoice.choose(login(username = "e", focused = LoginRole.USERNAME), code(), null, null))
    }

    @Test
    fun theCardOrContactFieldThePersonIsInDecides() {
        val card = form(FormKind.CARD_NUMBER, FormKind.CARD_CVV, focused = FormKind.CARD_CVV)
        // Over a guessed code field and over a login
        assertEquals(Fill.FORM, FillChoice.choose(null, code("guess"), card, null))
        assertEquals(Fill.FORM, FillChoice.choose(login(username = "e", password = "p"), code("guess"), card, null))
        // A contact field that isn't an email, with no password around
        val name = form(FormKind.NAME_FULL, focused = FormKind.NAME_FULL)
        assertEquals(Fill.FORM, FillChoice.choose(null, code("guess"), null, name))
        assertEquals(Fill.FORM, FillChoice.choose(login(username = "e"), code(), null, name))
        // With a password on the screen, a login
        assertEquals(Fill.LOGIN, FillChoice.choose(login(username = "e", password = "p", focused = LoginRole.PASSWORD), code(), null, name))
    }

    @Test
    fun keepsTheOldOrderWhenNothingFormLikeIsInFocus() {
        // A code field before a login nobody is in
        assertEquals(Fill.CODE, FillChoice.choose(login(username = "e", password = "p"), code("c"), null, null))
        // The login the person is in before a code field
        assertEquals(Fill.LOGIN, FillChoice.choose(login(username = "e", password = "p", focused = LoginRole.PASSWORD), code("c"), null, null))
        // A code field before a form the person isn't in
        assertEquals(Fill.CODE, FillChoice.choose(null, code("c"), form(FormKind.CARD_NUMBER, FormKind.CARD_CVV), null))
        // Forms last, then nothing
        assertEquals(Fill.FORM, FillChoice.choose(null, code(), form(FormKind.CARD_NUMBER), null))
        assertEquals(Fill.FORM, FillChoice.choose(login(), code(), null, form(FormKind.CITY, FormKind.POSTAL_CODE)))
        assertEquals(null, FillChoice.choose(null, code(), null, null))
        assertEquals(null, FillChoice.choose(login(), code(), null, null))
    }

    @Test
    fun `a part Android refuses is left out, not thrown`() {
        assertEquals("prompt", optionalPart { "prompt" })
        assertNull(optionalPart<String> { throw IllegalStateException("refused") })
    }

    @Test
    fun `a refused part is logged by its kind, without what it said`() {
        val said = mutableListOf<String>()
        val logger = java.util.logging.Logger.getLogger(FILL_LOG)
        val listener = object : java.util.logging.Handler() {
            override fun publish(record: java.util.logging.LogRecord) {
                said += record.message
            }

            override fun flush() {}

            override fun close() {}
        }
        logger.addHandler(listener)
        try {
            assertNull(optionalPart<String> { throw IllegalStateException("ada@example.org") })
        } finally {
            logger.removeHandler(listener)
        }
        assertEquals(listOf("Android refused a part of a fill reply: java.lang.IllegalStateException"), said)
    }
}

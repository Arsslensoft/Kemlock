package com.arsslensoft.klavidor.autofill

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

private data class FormNode(
    override val id: String? = null,
    override val autofillHints: List<String> = emptyList(),
    override val htmlTag: String? = null,
    override val htmlAttributes: Map<String, String> = emptyMap(),
    override val idEntry: String? = null,
    override val hint: String? = null,
    override val contentDescription: String? = null,
    override val inputType: Int = 0x1,
    override val maxLength: Int = -1,
    override val visible: Boolean = true,
    override val isText: Boolean = true,
    override val focused: Boolean = false,
    override val webDomain: String? = null,
    override val webScheme: String? = null,
    override val children: List<FieldNode<String>> = emptyList(),
    override val autofillOptions: List<String> = emptyList(),
    override val isList: Boolean = false,
) : FieldNode<String>

private fun screen(vararg nodes: FormNode, webDomain: String? = null, webScheme: String? = null) =
    listOf(FormNode(isText = false, webDomain = webDomain, webScheme = webScheme, children = nodes.toList()))

private fun card(vararg nodes: FormNode, webDomain: String? = null) = FormFinder.find(screen(*nodes, webDomain = webDomain, webScheme = "https"), FormGroup.CARD)

private fun identity(vararg nodes: FormNode, webDomain: String? = null) =
    FormFinder.find(screen(*nodes, webDomain = webDomain, webScheme = "https"), FormGroup.IDENTITY)

private fun kinds(form: FoundForm<String>) = form.fields.associate { it.id to it.kind }

class FormFinderTest {
    @Test
    fun findsACardFormByTheHintsAnAppSets() {
        val form = card(
            FormNode("n", autofillHints = listOf("creditCardNumber")),
            FormNode("m", autofillHints = listOf("creditCardExpirationMonth")),
            FormNode("y", autofillHints = listOf("creditCardExpirationYear")),
            FormNode("c", autofillHints = listOf("creditCardSecurityCode")),
        )
        assertEquals(
            mapOf("n" to FormKind.CARD_NUMBER, "m" to FormKind.CARD_EXPIRY_MONTH, "y" to FormKind.CARD_EXPIRY_YEAR, "c" to FormKind.CARD_CVV),
            kinds(form),
        )
        assertTrue(form.worthOffering(FormGroup.CARD))
    }

    @Test
    fun findsAWebCardFormByItsAutocompleteTokens() {
        val form = card(
            FormNode("n", htmlTag = "input", htmlAttributes = mapOf("autocomplete" to "cc-number")),
            FormNode("h", htmlTag = "input", htmlAttributes = mapOf("autocomplete" to "billing cc-name")),
            FormNode("e", htmlTag = "input", htmlAttributes = mapOf("autocomplete" to "cc-exp")),
            FormNode("c", htmlTag = "input", htmlAttributes = mapOf("autocomplete" to "cc-csc")),
            webDomain = "shop.example",
        )
        assertEquals(
            mapOf("n" to FormKind.CARD_NUMBER, "h" to FormKind.CARD_HOLDER, "e" to FormKind.CARD_EXPIRY, "c" to FormKind.CARD_CVV),
            kinds(form),
        )
        assertEquals("shop.example", form.webDomain)
    }

    @Test
    fun readsChromesPredictionsAndTheYearsLengthInThem() {
        val form = card(
            FormNode("e", htmlTag = "input", htmlAttributes = mapOf("computed-autofill-hints" to "CREDIT_CARD_EXP_DATE_4_DIGIT_YEAR")),
            FormNode("n", htmlTag = "input", htmlAttributes = mapOf("crowdsourcing-autofill-hints" to "CREDIT_CARD_NUMBER")),
        )
        assertEquals(FormKind.CARD_EXPIRY, form.fields.first { it.id == "e" }.kind)
        assertEquals(4, form.fields.first { it.id == "e" }.yearDigits)
        assertEquals(FormKind.CARD_NUMBER, form.fields.first { it.id == "n" }.kind)
    }

    @Test
    fun findsACardFormByWordsInEnglishAndFrench() {
        val english = card(
            FormNode("a", idEntry = "card_number"),
            FormNode("b", idEntry = "name_on_card"),
            FormNode("c", idEntry = "exp_month"),
            FormNode("d", idEntry = "exp_year"),
            FormNode("e", idEntry = "cvv"),
        )
        assertEquals(
            mapOf("a" to FormKind.CARD_NUMBER, "b" to FormKind.CARD_HOLDER, "c" to FormKind.CARD_EXPIRY_MONTH, "d" to FormKind.CARD_EXPIRY_YEAR, "e" to FormKind.CARD_CVV),
            kinds(english),
        )
        val french = card(
            FormNode("a", hint = "Numéro de carte"),
            FormNode("b", hint = "Nom du titulaire"),
            FormNode("c", hint = "Date d’expiration", htmlAttributes = mapOf("placeholder" to "MM/AA")),
            FormNode("d", hint = "Cryptogramme visuel"),
        )
        assertEquals(
            mapOf("a" to FormKind.CARD_NUMBER, "b" to FormKind.CARD_HOLDER, "c" to FormKind.CARD_EXPIRY, "d" to FormKind.CARD_CVV),
            kinds(french),
        )
    }

    @Test
    fun aCombinedExpiryHintIsOneFieldNotAMonth() {
        val form = card(FormNode("e", idEntry = "expiry", hint = "MM/YY"), FormNode("n", idEntry = "cardnumber"))
        assertEquals(FormKind.CARD_EXPIRY, form.fields.first { it.id == "e" }.kind)
        assertEquals("MM/YY", form.fields.first { it.id == "e" }.hint)
    }

    @Test
    fun aLoneUnnamedFieldIsNoCardForm() {
        assertTrue(card(FormNode("x", idEntry = "email_field")).isEmpty)
        // A single expiry alone is not enough to offer a card on
        assertFalse(card(FormNode("e", idEntry = "expiry")).worthOffering(FormGroup.CARD))
    }

    @Test
    fun aLoginFormIsNoCardOrIdentityForm() {
        val screen = arrayOf(
            FormNode("u", autofillHints = listOf("username")),
            FormNode("p", autofillHints = listOf("password"), inputType = 0x81),
        )
        assertTrue(card(*screen).isEmpty)
        assertTrue(identity(*screen).isEmpty)
    }

    @Test
    fun aCodeFieldIsNoCardField() {
        assertTrue(card(FormNode("c", autofillHints = listOf("smsOTPCode"))).isEmpty)
        assertTrue(identity(FormNode("c", idEntry = "otp_code")).isEmpty)
    }

    @Test
    fun findsIdentityFieldsByHints() {
        val form = identity(
            FormNode("g", autofillHints = listOf("personGivenName")),
            FormNode("f", autofillHints = listOf("personFamilyName")),
            FormNode("e", autofillHints = listOf("emailAddress")),
            FormNode("p", autofillHints = listOf("phoneNumber")),
            FormNode("s", autofillHints = listOf("streetAddress")),
            FormNode("c", autofillHints = listOf("addressLocality")),
            FormNode("z", autofillHints = listOf("postalCode")),
            FormNode("r", autofillHints = listOf("addressRegion")),
            FormNode("k", autofillHints = listOf("addressCountry")),
            FormNode("b", autofillHints = listOf("birthDateFull")),
        )
        assertEquals(
            mapOf(
                "g" to FormKind.NAME_GIVEN, "f" to FormKind.NAME_FAMILY, "e" to FormKind.EMAIL, "p" to FormKind.PHONE,
                "s" to FormKind.ADDRESS_STREET, "c" to FormKind.CITY, "z" to FormKind.POSTAL_CODE, "r" to FormKind.REGION,
                "k" to FormKind.COUNTRY, "b" to FormKind.BIRTH_DATE,
            ),
            kinds(form),
        )
        assertTrue(form.worthOffering(FormGroup.IDENTITY))
    }

    @Test
    fun findsIdentityFieldsByWordsInEnglishAndFrench() {
        val form = identity(
            FormNode("1", idEntry = "first_name"),
            FormNode("2", idEntry = "lastName"),
            FormNode("3", hint = "Prénom"),
            FormNode("4", hint = "Adresse"),
            FormNode("5", hint = "Complément d’adresse"),
            FormNode("6", hint = "Code postal"),
            FormNode("7", hint = "Ville"),
            FormNode("8", hint = "Pays"),
            FormNode("9", hint = "Téléphone"),
            FormNode("10", hint = "Société"),
            FormNode("11", hint = "Date de naissance", htmlAttributes = mapOf("placeholder" to "JJ/MM/AAAA")),
        )
        val k = kinds(form)
        // A second given name leaves the first alone
        assertEquals(FormKind.NAME_GIVEN, k["1"])
        assertEquals(FormKind.NAME_FAMILY, k["2"])
        assertNull(k["3"])
        assertEquals(FormKind.ADDRESS_LINE1, k["4"])
        assertEquals(FormKind.ADDRESS_LINE2, k["5"])
        assertEquals(FormKind.POSTAL_CODE, k["6"])
        assertEquals(FormKind.CITY, k["7"])
        assertEquals(FormKind.COUNTRY, k["8"])
        assertEquals(FormKind.PHONE, k["9"])
        assertEquals(FormKind.COMPANY, k["10"])
        assertEquals(FormKind.BIRTH_DATE, k["11"])
    }

    @Test
    fun anEmailAddressIsNotAnAddress() {
        val form = identity(FormNode("e", hint = "Adresse e-mail"), FormNode("n", hint = "Nom complet"))
        assertEquals(FormKind.EMAIL, kinds(form)["e"])
        assertEquals(FormKind.NAME_FULL, kinds(form)["n"])
    }

    @Test
    fun aBirthdayInThreeFieldsIsDayMonthYear() {
        val form = identity(
            FormNode("d", htmlAttributes = mapOf("name" to "birth_day")),
            FormNode("m", htmlAttributes = mapOf("name" to "birth_month")),
            FormNode("y", htmlAttributes = mapOf("name" to "birth_year")),
        )
        assertEquals(mapOf("d" to FormKind.BIRTH_DAY, "m" to FormKind.BIRTH_MONTH, "y" to FormKind.BIRTH_YEAR), kinds(form))
    }

    @Test
    fun aListFieldIsFoundWithItsOptions() {
        val form = card(
            FormNode("n", autofillHints = listOf("creditCardNumber")),
            FormNode("m", autofillHints = listOf("creditCardExpirationMonth"), isText = false, isList = true, autofillOptions = listOf("Month", "01", "02")),
        )
        val month = form.fields.first { it.id == "m" }
        assertTrue(month.isList)
        assertEquals(listOf("Month", "01", "02"), month.options)
    }

    @Test
    fun keepsOnlyTheFieldsOfTheSiteBeingFilled() {
        val frame = FormNode(isText = false, webDomain = "ads.example", webScheme = "https", children = listOf(FormNode("ad", autofillHints = listOf("creditCardNumber"))))
        val form = FormFinder.find(
            screen(FormNode("n", autofillHints = listOf("creditCardNumber"), focused = true), frame, webDomain = "shop.example", webScheme = "https"),
            FormGroup.CARD,
        )
        assertEquals(listOf("n"), form.ids)
        assertEquals("shop.example", form.webDomain)
        assertEquals(FormKind.CARD_NUMBER, form.focused)
    }

    @Test
    fun anIdentityOffersOnTwoKindsOrAnExplicitFocusedField() {
        assertFalse(identity(FormNode("c", idEntry = "city")).worthOffering(FormGroup.IDENTITY))
        assertTrue(identity(FormNode("c", autofillHints = listOf("postalAddress"), focused = true)).worthOffering(FormGroup.IDENTITY))
        assertTrue(identity(FormNode("c", idEntry = "city"), FormNode("z", idEntry = "zip")).worthOffering(FormGroup.IDENTITY))
    }

    @Test
    fun ignoresHiddenAndPasswordFields() {
        assertTrue(card(FormNode("n", autofillHints = listOf("creditCardNumber"), visible = false)).isEmpty)
        assertTrue(card(FormNode("n", idEntry = "card_number", inputType = 0x81)).isEmpty)
    }

    @Test
    fun otherCardsAndIdsAreNoCardNumber() {
        for (name in listOf("gift_card_number", "loyalty_card_number", "library_card_number", "membership_card_no", "id_card_number", "numero_carte_cadeau", "numero_carte_fidelite", "pan_number", "cid", "customer_cid")) {
            assertTrue(name, card(FormNode("f", idEntry = name)).isEmpty)
        }
        // A card's own words still are
        assertEquals(mapOf("f" to FormKind.CARD_NUMBER), kinds(card(FormNode("f", idEntry = "card_pan"))))
        assertEquals(mapOf("f" to FormKind.CARD_NUMBER), kinds(card(FormNode("f", idEntry = "credit_card_number"))))
        assertEquals(mapOf("f" to FormKind.CARD_CVV), kinds(card(FormNode("f", idEntry = "card_cid"))))
    }

    @Test
    fun anExplicitFieldBeatsAnEarlierGuessOfTheSameKind() {
        val form = identity(
            FormNode("guess", idEntry = "contact_email"),
            FormNode("said", autofillHints = listOf("emailAddress")),
            FormNode("name", autofillHints = listOf("name")),
        )
        assertEquals(mapOf("said" to FormKind.EMAIL, "name" to FormKind.NAME_FULL), kinds(form))
        // With no explicit one the first guess stays
        assertEquals(listOf("first"), identity(FormNode("first", idEntry = "email"), FormNode("again", idEntry = "confirm_email")).ids)
        // Screen order is kept
        assertEquals(listOf("name", "said"), identity(FormNode("name", autofillHints = listOf("name")), FormNode("guess", idEntry = "email"), FormNode("said", autofillHints = listOf("email"))).ids)
    }

    @Test
    fun aCompatFormTakesItsSiteFromTheAddressBarBesideIt() {
        val bar = FormNode("bar", idEntry = "url_bar", webDomain = "shop.example/checkout?step=2")
        val form = FormNode(isText = false, children = listOf(bar, FormNode(isText = false, children = listOf(FormNode("n", autofillHints = listOf("creditCardNumber"))))))
        val found = FormFinder.find(listOf(form), FormGroup.CARD, compat = true)
        assertEquals(listOf("n"), found.ids)
        assertEquals("shop.example", found.webDomain)
        assertNull(FormFinder.find(listOf(form), FormGroup.CARD).webDomain)
        // The bar is no field, and ignores the form while it is being typed in
        val typing = FormNode("bar", idEntry = "url_bar", webDomain = "shop.example", focused = true)
        assertTrue(FormFinder.find(listOf(FormNode(isText = false, children = listOf(typing, FormNode("n", autofillHints = listOf("creditCardNumber"))))), FormGroup.CARD, compat = true).isEmpty)
    }
}

package com.arsslensoft.klavidor.autofill

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.util.Locale

private fun field(kind: FormKind, maxLength: Int = -1, hint: String? = null, options: List<String> = emptyList(), yearDigits: Int? = null, htmlType: String? = null) =
    FormField("f", kind, maxLength, hint, options, options.isNotEmpty(), yearDigits, htmlType = htmlType)

private fun text(value: FormValue?) = (value as? FormValue.Text)?.text

private val card = CardEntry("v", "c1", "Everyday", "Ada Lovelace", "4111111111111111", "Visa", 5, 2029, "123")

class FormValuesTest {
    @Test
    fun fillsTheNumberHolderAndCode() {
        assertEquals("4111111111111111", text(FormValues.card(card, field(FormKind.CARD_NUMBER))))
        assertEquals("Ada Lovelace", text(FormValues.card(card, field(FormKind.CARD_HOLDER))))
        assertEquals("123", text(FormValues.card(card, field(FormKind.CARD_CVV))))
    }

    @Test
    fun fillsACombinedExpiryAsTheFormAsksForIt() {
        assertEquals("05/29", text(FormValues.card(card, field(FormKind.CARD_EXPIRY))))
        assertEquals("05/29", text(FormValues.card(card, field(FormKind.CARD_EXPIRY, hint = "MM/YY"))))
        assertEquals("05/2029", text(FormValues.card(card, field(FormKind.CARD_EXPIRY, hint = "MM/YYYY"))))
        assertEquals("05 / 29", text(FormValues.card(card, field(FormKind.CARD_EXPIRY, hint = "MM / YY"))))
        assertEquals("05-29", text(FormValues.card(card, field(FormKind.CARD_EXPIRY, hint = "MM-AA"))))
        assertEquals("0529", text(FormValues.card(card, field(FormKind.CARD_EXPIRY, maxLength = 4))))
        assertEquals("05/2029", text(FormValues.card(card, field(FormKind.CARD_EXPIRY, maxLength = 7))))
        assertEquals("052029", text(FormValues.card(card, field(FormKind.CARD_EXPIRY, maxLength = 6))))
        assertEquals("05/2029", text(FormValues.card(card, field(FormKind.CARD_EXPIRY, yearDigits = 4))))
    }

    @Test
    fun aSpacedSeparatorDropsToFitTheRoom() {
        assertEquals("05/29", text(FormValues.card(card, field(FormKind.CARD_EXPIRY, hint = "MM / YY", maxLength = 5))))
    }

    @Test
    fun fillsMonthAndYearAsTextOfTwoOrFourDigits() {
        assertEquals("05", text(FormValues.card(card, field(FormKind.CARD_EXPIRY_MONTH))))
        assertEquals("5", text(FormValues.card(card, field(FormKind.CARD_EXPIRY_MONTH, maxLength = 1))))
        assertEquals("2029", text(FormValues.card(card, field(FormKind.CARD_EXPIRY_YEAR))))
        assertEquals("29", text(FormValues.card(card, field(FormKind.CARD_EXPIRY_YEAR, maxLength = 2))))
        assertEquals("29", text(FormValues.card(card, field(FormKind.CARD_EXPIRY_YEAR, hint = "YY"))))
        assertEquals("29", text(FormValues.card(card, field(FormKind.CARD_EXPIRY_YEAR, yearDigits = 2))))
    }

    @Test
    fun picksTheMonthAndYearOfAList() {
        val months = listOf("Month", "01", "02", "03", "04", "05", "06")
        assertEquals(FormValue.Option(5), FormValues.card(card, field(FormKind.CARD_EXPIRY_MONTH, options = months)))
        assertEquals(FormValue.Option(5), FormValues.card(card, field(FormKind.CARD_EXPIRY_MONTH, options = listOf("Mois", "Janvier", "Février", "Mars", "Avril", "Mai"))))
        assertEquals(FormValue.Option(4), FormValues.card(card, field(FormKind.CARD_EXPIRY_MONTH, options = listOf("Month", "Jan", "Feb", "Mar", "May"))))
        assertEquals(FormValue.Option(2), FormValues.card(card, field(FormKind.CARD_EXPIRY_YEAR, options = listOf("Year", "2028", "2029", "2030"))))
        assertEquals(FormValue.Option(2), FormValues.card(card, field(FormKind.CARD_EXPIRY_YEAR, options = listOf("YY", "28", "29", "30"))))
        assertNull(FormValues.card(card, field(FormKind.CARD_EXPIRY_YEAR, options = listOf("Year", "2031"))))
    }

    @Test
    fun aCardWithoutAnExpiryFillsNone() {
        val bare = CardEntry("v", "c2", "Bare", number = "4111111111111111")
        assertNull(FormValues.card(bare, field(FormKind.CARD_EXPIRY)))
        assertNull(FormValues.card(bare, field(FormKind.CARD_EXPIRY_MONTH)))
        assertNull(FormValues.card(bare, field(FormKind.CARD_CVV)))
    }

    private val identity = IdentityEntry(
        "v", "i1", "Me", title = "Ms", givenName = "Ada", middleName = "Augusta", familyName = "Lovelace", company = "Analytical Engines",
        email = "ada@example.org", phone = "+33 1 23 45 67 89", birthDate = "1815-12-10",
        address = AddressEntry(listOf("12 rue de la Paix", "Bâtiment B"), "Paris", "Île-de-France", "75002", "FR"),
    )

    @Test
    fun fillsTheNamePartsAndContactDetails() {
        assertEquals("Ada Augusta Lovelace", text(FormValues.identity(identity, field(FormKind.NAME_FULL))))
        assertEquals("Ada", text(FormValues.identity(identity, field(FormKind.NAME_GIVEN))))
        assertEquals("Augusta", text(FormValues.identity(identity, field(FormKind.NAME_MIDDLE))))
        assertEquals("Lovelace", text(FormValues.identity(identity, field(FormKind.NAME_FAMILY))))
        assertEquals("Ms", text(FormValues.identity(identity, field(FormKind.NAME_PREFIX))))
        assertEquals("ada@example.org", text(FormValues.identity(identity, field(FormKind.EMAIL))))
        assertEquals("+33 1 23 45 67 89", text(FormValues.identity(identity, field(FormKind.PHONE))))
        assertEquals("Analytical Engines", text(FormValues.identity(identity, field(FormKind.COMPANY))))
    }

    @Test
    fun fillsTheAddress() {
        assertEquals("12 rue de la Paix", text(FormValues.identity(identity, field(FormKind.ADDRESS_LINE1))))
        assertEquals("Bâtiment B", text(FormValues.identity(identity, field(FormKind.ADDRESS_LINE2))))
        assertNull(FormValues.identity(identity, field(FormKind.ADDRESS_LINE3)))
        assertEquals("12 rue de la Paix, Bâtiment B", text(FormValues.identity(identity, field(FormKind.ADDRESS_STREET))))
        assertEquals("Paris", text(FormValues.identity(identity, field(FormKind.CITY))))
        assertEquals("75002", text(FormValues.identity(identity, field(FormKind.POSTAL_CODE))))
        assertEquals("Île-de-France", text(FormValues.identity(identity, field(FormKind.REGION))))
        assertEquals(FormValue.Option(2), FormValues.identity(identity, field(FormKind.REGION, options = listOf("Region", "Bretagne", "Ile de France"))))
    }

    @Test
    fun fillsACountryAsItsNameItsCodeOrAnOption() {
        assertEquals("France", text(FormValues.identity(identity, field(FormKind.COUNTRY), Locale.ENGLISH)))
        assertEquals("France", text(FormValues.identity(identity, field(FormKind.COUNTRY), Locale.FRENCH)))
        assertEquals("FR", text(FormValues.identity(identity, field(FormKind.COUNTRY, maxLength = 2), Locale.ENGLISH)))
        assertEquals(FormValue.Option(2), FormValues.identity(identity, field(FormKind.COUNTRY, options = listOf("Country", "Germany", "France", "Spain"))))
        assertEquals(FormValue.Option(2), FormValues.identity(identity, field(FormKind.COUNTRY, options = listOf("Country", "DE", "FR"))))
        assertEquals(FormValue.Option(1), FormValues.identity(identity, field(FormKind.COUNTRY, options = listOf("Pays", "FR - France", "ES - Espagne"))))
        // A country typed by hand stays as it was
        val typed = identity.let { IdentityEntry("v", "i2", "Typed", address = AddressEntry(country = "Narnia")) }
        assertEquals("Narnia", text(FormValues.identity(typed, field(FormKind.COUNTRY))))
    }

    @Test
    fun aCountryNameIsFoundInEnglishOrFrench() {
        assertEquals("FR", FormValues.isoCode("France"))
        assertEquals("DE", FormValues.isoCode("Allemagne"))
        assertEquals("DE", FormValues.isoCode("de"))
        assertNull(FormValues.isoCode("Narnia"))
    }

    @Test
    fun fillsABirthdayInTheOrderTheFormShows() {
        assertEquals("1815-12-10", text(FormValues.identity(identity, field(FormKind.BIRTH_DATE))))
        assertEquals("1815-12-10", text(FormValues.identity(identity, field(FormKind.BIRTH_DATE, hint = "dd/mm/yyyy", htmlType = "date"))))
        assertEquals("10/12/1815", text(FormValues.identity(identity, field(FormKind.BIRTH_DATE, hint = "JJ/MM/AAAA"))))
        assertEquals("12-10-1815", text(FormValues.identity(identity, field(FormKind.BIRTH_DATE, hint = "MM-DD-YYYY"))))
        assertEquals("10.12.15", text(FormValues.identity(identity, field(FormKind.BIRTH_DATE, hint = "dd.mm.yy"))))
        assertEquals("10", text(FormValues.identity(identity, field(FormKind.BIRTH_DAY))))
        assertEquals("12", text(FormValues.identity(identity, field(FormKind.BIRTH_MONTH))))
        assertEquals("1815", text(FormValues.identity(identity, field(FormKind.BIRTH_YEAR))))
        assertEquals(FormValue.Option(3), FormValues.identity(identity, field(FormKind.BIRTH_DAY, options = listOf("Day", "1", "2", "10"))))
    }

    @Test
    fun anUnreadableBirthdayIsFilledAsItIs() {
        val odd = IdentityEntry("v", "i3", "Odd", birthDate = "long ago")
        assertEquals("long ago", text(FormValues.identity(odd, field(FormKind.BIRTH_DATE))))
        assertNull(FormValues.identity(odd, field(FormKind.BIRTH_YEAR)))
    }

    @Test
    fun theFullNameFallsBackToTheItemsName() {
        val named = IdentityEntry("v", "i4", "Work me", email = "a@b.c")
        assertEquals("Work me", text(FormValues.identity(named, field(FormKind.NAME_FULL))))
        assertNull(FormValues.identity(named, field(FormKind.NAME_GIVEN)))
    }
}

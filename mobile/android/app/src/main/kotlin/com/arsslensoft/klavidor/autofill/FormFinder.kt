package com.arsslensoft.klavidor.autofill

import java.text.Normalizer

/** The two kinds of form besides logins and codes that AutoFill fills. */
enum class FormGroup { CARD, IDENTITY }

/** What a field of a payment or contact form is for. */
enum class FormKind(val group: FormGroup) {
    CARD_NUMBER(FormGroup.CARD),
    CARD_HOLDER(FormGroup.CARD),

    /** Month and year in one field: `05/29`, `05/2029`, `0529`. */
    CARD_EXPIRY(FormGroup.CARD),
    CARD_EXPIRY_MONTH(FormGroup.CARD),
    CARD_EXPIRY_YEAR(FormGroup.CARD),
    CARD_CVV(FormGroup.CARD),

    NAME_PREFIX(FormGroup.IDENTITY),
    NAME_FULL(FormGroup.IDENTITY),
    NAME_GIVEN(FormGroup.IDENTITY),
    NAME_MIDDLE(FormGroup.IDENTITY),
    NAME_FAMILY(FormGroup.IDENTITY),
    EMAIL(FormGroup.IDENTITY),
    PHONE(FormGroup.IDENTITY),

    /** The whole street address in one field (a text area, or `street-address`). */
    ADDRESS_STREET(FormGroup.IDENTITY),
    ADDRESS_LINE1(FormGroup.IDENTITY),
    ADDRESS_LINE2(FormGroup.IDENTITY),
    ADDRESS_LINE3(FormGroup.IDENTITY),
    CITY(FormGroup.IDENTITY),
    REGION(FormGroup.IDENTITY),
    POSTAL_CODE(FormGroup.IDENTITY),
    COUNTRY(FormGroup.IDENTITY),
    COMPANY(FormGroup.IDENTITY),
    BIRTH_DATE(FormGroup.IDENTITY),
    BIRTH_DAY(FormGroup.IDENTITY),
    BIRTH_MONTH(FormGroup.IDENTITY),
    BIRTH_YEAR(FormGroup.IDENTITY),
}

/**
 * A field of a card or identity form: the id the framework fills by, what it is for, and what the
 * value must fit: the characters it takes ([maxLength], 0 or less for no limit), what the form
 * shows in it as a hint such as `MM/YY` ([hint]), and for a list its [options]. [yearDigits] is
 * the year's length when Chrome or the page said so. [explicit] is whether the app or page said
 * what the field is, rather than the words of its name.
 */
data class FormField<T>(
    val id: T,
    val kind: FormKind,
    val maxLength: Int = -1,
    val hint: String? = null,
    val options: List<String> = emptyList(),
    val isList: Boolean = false,
    val yearDigits: Int? = null,
    val explicit: Boolean = false,
    val htmlType: String? = null,
)

/**
 * The fields of one [FormGroup] found on a screen, with the website they belong to when they
 * belong to one: the nearest web domain above the focused field, or the first. [focused] is what
 * the field the person is in is for, when it is one of [fields].
 */
data class FoundForm<T>(
    val fields: List<FormField<T>>,
    val webDomain: String?,
    val webScheme: String?,
    val focused: FormKind?,
) {
    val isEmpty: Boolean get() = fields.isEmpty()

    val kinds: Set<FormKind> get() = fields.map { it.kind }.toSet()

    /** The ids of every field, to hand a dataset. */
    val ids: List<T> get() = fields.map { it.id }

    /**
     * Whether the form is one to offer a card or an identity on. A card form has a number, or
     * says in two fields that it is one; an identity form has two kinds of detail, or the person
     * is in a field the app said outright is one.
     */
    fun worthOffering(group: FormGroup): Boolean = when (group) {
        FormGroup.CARD -> FormKind.CARD_NUMBER in kinds || kinds.size >= 2
        FormGroup.IDENTITY -> kinds.size >= 2 || (focused != null && fields.any { it.kind == focused && it.explicit })
    }
}

/**
 * Finds the fields of card and identity forms (the payment and contact forms of apps and
 * websites): by what apps and pages say outright (autofill hints, `autocomplete` tokens,
 * Chrome's predictions), and otherwise by the words of a field's id, hint, label and name, in
 * English and French. Free of Android classes, so the JVM tests build screens by hand.
 */
object FormFinder {
    // What apps say through View's and androidx's hints, and what pages say through autocomplete (which Chrome hands over as hints too).
    private val tokens: Map<String, FormKind> = mapOf(
        "creditcardnumber" to FormKind.CARD_NUMBER,
        "cc-number" to FormKind.CARD_NUMBER,
        "cc-name" to FormKind.CARD_HOLDER,
        "creditcardsecuritycode" to FormKind.CARD_CVV,
        "cc-csc" to FormKind.CARD_CVV,
        "creditcardexpirationdate" to FormKind.CARD_EXPIRY,
        "cc-exp" to FormKind.CARD_EXPIRY,
        "creditcardexpirationmonth" to FormKind.CARD_EXPIRY_MONTH,
        "cc-exp-month" to FormKind.CARD_EXPIRY_MONTH,
        "creditcardexpirationyear" to FormKind.CARD_EXPIRY_YEAR,
        "cc-exp-year" to FormKind.CARD_EXPIRY_YEAR,
        "name" to FormKind.NAME_FULL,
        "personname" to FormKind.NAME_FULL,
        "persongivenname" to FormKind.NAME_GIVEN,
        "given-name" to FormKind.NAME_GIVEN,
        "personmiddlename" to FormKind.NAME_MIDDLE,
        "additional-name" to FormKind.NAME_MIDDLE,
        "middle-name" to FormKind.NAME_MIDDLE,
        "personfamilyname" to FormKind.NAME_FAMILY,
        "family-name" to FormKind.NAME_FAMILY,
        "personnameprefix" to FormKind.NAME_PREFIX,
        "honorific-prefix" to FormKind.NAME_PREFIX,
        "emailaddress" to FormKind.EMAIL,
        "email" to FormKind.EMAIL,
        "phone" to FormKind.PHONE,
        "phonenumber" to FormKind.PHONE,
        "phonenational" to FormKind.PHONE,
        "tel" to FormKind.PHONE,
        "tel-national" to FormKind.PHONE,
        "postaladdress" to FormKind.ADDRESS_STREET,
        "streetaddress" to FormKind.ADDRESS_STREET,
        "street-address" to FormKind.ADDRESS_STREET,
        "address-line1" to FormKind.ADDRESS_LINE1,
        "address-line2" to FormKind.ADDRESS_LINE2,
        "extendedaddress" to FormKind.ADDRESS_LINE2,
        "address-line3" to FormKind.ADDRESS_LINE3,
        "addresslocality" to FormKind.CITY,
        "address-level2" to FormKind.CITY,
        "addressregion" to FormKind.REGION,
        "address-level1" to FormKind.REGION,
        "postalcode" to FormKind.POSTAL_CODE,
        "postal-code" to FormKind.POSTAL_CODE,
        "addresscountry" to FormKind.COUNTRY,
        "country" to FormKind.COUNTRY,
        "country-name" to FormKind.COUNTRY,
        "organization" to FormKind.COMPANY,
        "birthdatefull" to FormKind.BIRTH_DATE,
        "bday" to FormKind.BIRTH_DATE,
        "birthdateday" to FormKind.BIRTH_DAY,
        "bday-day" to FormKind.BIRTH_DAY,
        "birthdatemonth" to FormKind.BIRTH_MONTH,
        "bday-month" to FormKind.BIRTH_MONTH,
        "birthdateyear" to FormKind.BIRTH_YEAR,
        "bday-year" to FormKind.BIRTH_YEAR,
    )

    // Chrome's own field types, handed over beside the hints; the year's length is part of the type.
    private val chromeTypes: Map<String, Pair<FormKind, Int?>> = mapOf(
        "CREDIT_CARD_NUMBER" to (FormKind.CARD_NUMBER to null),
        "CREDIT_CARD_NAME_FULL" to (FormKind.CARD_HOLDER to null),
        "CREDIT_CARD_NAME_FIRST" to (FormKind.CARD_HOLDER to null),
        "CREDIT_CARD_NAME_LAST" to (FormKind.CARD_HOLDER to null),
        "CREDIT_CARD_VERIFICATION_CODE" to (FormKind.CARD_CVV to null),
        "CREDIT_CARD_STANDALONE_VERIFICATION_CODE" to (FormKind.CARD_CVV to null),
        "CREDIT_CARD_EXP_MONTH" to (FormKind.CARD_EXPIRY_MONTH to null),
        "CREDIT_CARD_EXP_2_DIGIT_YEAR" to (FormKind.CARD_EXPIRY_YEAR to 2),
        "CREDIT_CARD_EXP_4_DIGIT_YEAR" to (FormKind.CARD_EXPIRY_YEAR to 4),
        "CREDIT_CARD_EXP_DATE_2_DIGIT_YEAR" to (FormKind.CARD_EXPIRY to 2),
        "CREDIT_CARD_EXP_DATE_4_DIGIT_YEAR" to (FormKind.CARD_EXPIRY to 4),
        "NAME_FULL" to (FormKind.NAME_FULL to null),
        "NAME_FIRST" to (FormKind.NAME_GIVEN to null),
        "NAME_MIDDLE" to (FormKind.NAME_MIDDLE to null),
        "NAME_LAST" to (FormKind.NAME_FAMILY to null),
        "NAME_HONORIFIC_PREFIX" to (FormKind.NAME_PREFIX to null),
        "EMAIL_ADDRESS" to (FormKind.EMAIL to null),
        "PHONE_HOME_WHOLE_NUMBER" to (FormKind.PHONE to null),
        "PHONE_HOME_CITY_AND_NUMBER" to (FormKind.PHONE to null),
        "PHONE_HOME_NUMBER" to (FormKind.PHONE to null),
        "ADDRESS_HOME_STREET_ADDRESS" to (FormKind.ADDRESS_STREET to null),
        "ADDRESS_HOME_LINE1" to (FormKind.ADDRESS_LINE1 to null),
        "ADDRESS_HOME_LINE2" to (FormKind.ADDRESS_LINE2 to null),
        "ADDRESS_HOME_LINE3" to (FormKind.ADDRESS_LINE3 to null),
        "ADDRESS_HOME_CITY" to (FormKind.CITY to null),
        "ADDRESS_HOME_STATE" to (FormKind.REGION to null),
        "ADDRESS_HOME_ZIP" to (FormKind.POSTAL_CODE to null),
        "ADDRESS_HOME_COUNTRY" to (FormKind.COUNTRY to null),
        "COMPANY_NAME" to (FormKind.COMPANY to null),
        "BIRTHDATE_DAY" to (FormKind.BIRTH_DAY to null),
        "BIRTHDATE_MONTH" to (FormKind.BIRTH_MONTH to null),
        "BIRTHDATE_4_DIGIT_YEAR" to (FormKind.BIRTH_YEAR to 4),
    )
    private val chromePredictions = listOf("computed-autofill-hints", "crowdsourcing-autofill-hints", "ua-autofill-hints", "crowdsourcing-predictions-autofill-hints")

    // Autocomplete says where a field's data is for (`billing`, `shipping`, `section-x`) before what it is
    private val autocompleteScopes = Regex("^(?:section-.*|shipping|billing|home|work|mobile|fax|pager)$")

    private const val CLASS_MASK = 0x0000000f
    private const val CLASS_TEXT = 0x00000001
    private const val VARIATION_MASK = 0x00000ff0
    private const val TEXT_PASSWORD = 0x00000080
    private const val TEXT_WEB_PASSWORD = 0x000000e0
    private const val TEXT_VISIBLE_PASSWORD = 0x00000090
    private const val TEXT_EMAIL = 0x00000020
    private const val TEXT_WEB_EMAIL = 0x000000d0
    private const val TEXT_POSTAL = 0x00000070
    private const val TEXT_PERSON_NAME = 0x00000060
    private const val CLASS_PHONE = 0x00000003
    private const val CLASS_DATETIME = 0x00000004

    private val wordBreak = Regex("(?<=\\p{Ll})(?=\\p{Lu})|(?<=\\p{Lu})(?=\\p{Lu}\\p{Ll})|[^\\p{L}\\p{N}]+")

    // ─── Words, in English and French ──────────────────────────────────────────

    private val cvvWords = Regex("(?:\\b(?:cvv2?|cvc2?|csc|cvn)\\b|card[ _-]?cid|security[ _-]?code|code de securite|cryptogramme|crypto[ _-]?visuel|verification[ _-]?(?:value|number)|card[ _-]?(?:verification|security))")
    private val holderWords = Regex(
        "(?:(?:card|carte|cc)[ _-]?(?:holder|owner|name|nom)|name[ _-]on[ _-](?:the[ _-])?card|nom[ _-](?:du[ _-])?(?:titulaire|porteur)|titulaire|porteur|nom[ _-]sur[ _-]la[ _-]carte|ccname)",
    )
    private val numberWords = Regex(
        "(?:(?:card|carte|cc)[ _-]?(?:num|number|no|nr|numero)|(?:num|numero|number)[ _-]?(?:de[ _-])?(?:la[ _-])?(?:card|carte)|ccnum|cardnumber|credit[ _-]?card|carte[ _-](?:bancaire|bleue|de[ _-]credit)|(?:card|carte|cc)[ _-]?pan)",
    )

    // Cards that are not payment cards: a gift, loyalty or library card, an ID card, a SIM; their numbers are no card's.
    private val notPaymentCards = Regex(
        "(?:gift|loyalty|voucher|membership|library|reward|points|\\bid[ _-]?card|identity[ _-]?card|identite|\\bsim\\b|store[ _-]?card|" +
            "cadeau|fidelite|bibliotheque|abonnement|adherent)",
    )
    private val expiryWords = Regex("(?:expir|\\bexp\\b|exp[ _-]?(?:date|month|year|mm|yy)|validite|valable|valide|date de fin|valid[ _-]?(?:thru|until|to))")
    private val monthWords = Regex("(?:month|mois|\\bmm\\b|\\bmonth\\b)")
    private val yearWords = Regex("(?:year|annee|\\byy(?:yy)?\\b|\\baa(?:aa)?\\b|\\bjj\\b)")
    private val dayWords = Regex("(?:\\bday\\b|\\bjour\\b|\\bdd\\b|\\bjj\\b)")

    private val emailWords = Regex("(?:e[ _-]?mail|courriel|\\bmail\\b)")
    private val phoneWords = Regex("(?:phone|telephone|\\btel\\b|\\bmobile\\b|portable|\\bgsm\\b|cellphone|cell[ _-]?number)")
    private val birthWords = Regex("(?:birth|bday|\\bdob\\b|naissance|anniversaire)")
    private val postalWords = Regex("(?:\\bzip\\b|zip[ _-]?code|postal|postcode|post[ _-]?code|code[ _-]?postal|\\bcp\\b)")
    private val cityWords = Regex("(?:\\bcity\\b|\\btown\\b|\\bville\\b|commune|locality|localite)")
    private val regionWords = Regex("(?:\\bstate\\b|province|\\bregion\\b|departement|\\bcounty\\b|prefecture)")
    private val countryWords = Regex("(?:\\bcountry\\b|\\bpays\\b|\\bnation\\b)")
    private val companyWords = Regex("(?:company|organization|organisation|societe|entreprise|employer|raison sociale)")
    private val addressWords = Regex("(?:address|adresse|\\bstreet\\b|\\brue\\b|\\baddr\\b)")
    private val line2Words = Regex("(?:(?:line|ligne|address|adresse|addr|street)[ _-]?(?:2|two|deux)|complement|apartment|\\bapt\\b|\\bsuite\\b|batiment|building|extended)")
    private val line3Words = Regex("(?:(?:line|ligne|address|adresse|addr|street)[ _-]?(?:3|three|trois))")
    private val givenWords = Regex("(?:first[ _-]?name|given[ _-]?name|\\bfname\\b|forename|prenom)")
    private val middleWords = Regex("(?:middle|additional[ _-]?name|second[ _-]?prenom)")
    private val familyWords = Regex("(?:last[ _-]?name|family[ _-]?name|surname|\\blname\\b|nom[ _-]de[ _-]famille)")
    private val fullWords = Regex("(?:full[ _-]?name|your[ _-]?name|complete[ _-]?name|nom[ _-]complet|nom[ _-]et[ _-]prenom|nom[ _-]prenom|prenom[ _-]nom)")
    private val prefixWords = setOf("salutation", "honorific", "civilite", "title", "prefix", "civility")
    private val notIdentity = Regex("(?:search|recherche|query|captcha|username|user[ _-]?name|login|identifiant|password|passwd|mot de passe|otp|promo|coupon|voucher)")
    private val skippedTypes = setOf("password", "checkbox", "radio", "hidden", "submit", "button", "file", "image", "reset", "range", "color", "search")

    // ─── Finding ───────────────────────────────────────────────────────────────

    private class Hit<T>(val node: FieldNode<T>, val kind: FormKind, val explicit: Boolean, val yearDigits: Int?)

    private data class Site(val domain: String, val scheme: String?)

    /** The fields of [group] on the screen under [roots], of the one site the person is filling. */
    fun <T> find(roots: List<FieldNode<T>>, group: FormGroup, compat: Boolean = false): FoundForm<T> {
        val bar = if (compat) CompatSite.find(roots) else null
        if (bar?.focused == true) return FoundForm(emptyList(), null, null, null)
        val hits = mutableListOf<Hit<T>>()
        val siteOf = HashMap<T, Site?>()
        var focused: FieldNode<T>? = null

        fun visit(node: FieldNode<T>, inherited: Site?) {
            val site = node.webDomain?.takeIf { it.isNotBlank() }?.let { Site(it, node.webScheme) } ?: inherited
            val id = node.id
            if (id != null && node.visible && (node.isText || node.isList) && !(compat && CompatSite.isBar(node))) {
                siteOf[id] = site
                if (node.focused && focused == null) focused = node
                classify(node)?.let { if (it.kind.group == group) hits += Hit(node, it.kind, it.explicit, it.yearDigits) }
            }
            node.children.forEach { visit(it, site) }
        }
        roots.forEach { visit(it, null) }

        val inFocus = focused
        val anchor = hits.firstOrNull { it.node === inFocus } ?: hits.firstOrNull()
        val site = anchor?.let { siteOf[it.node.id!!] }
        // One field for each kind, in screen order: a form's second email field confirms the first.
        // A field the app or page said outright beats a guess from its words, wherever it comes.
        val siteHits = hits.filter { siteOf[it.node.id!!] == site }
        val chosen = siteHits.groupBy { it.kind }.mapValues { (_, same) -> same.firstOrNull { it.explicit } ?: same.first() }
        val onSite = siteHits.filter { chosen[it.kind] === it }
        val fields = onSite.map { hit ->
            val node = hit.node
            FormField<T>(
                id = node.id!!,
                kind = hit.kind,
                maxLength = node.maxLength.takeIf { it > 0 } ?: node.htmlAttributes["maxlength"]?.toIntOrNull() ?: -1,
                hint = listOfNotNull(node.hint, node.htmlAttributes["placeholder"]).firstOrNull { it.isNotBlank() },
                options = if (node.isList) node.autofillOptions else emptyList(),
                isList = node.isList,
                yearDigits = hit.yearDigits,
                explicit = hit.explicit,
                htmlType = node.htmlAttributes["type"]?.lowercase(),
            )
        }
        val focusedKind = onSite.firstOrNull { it.node === inFocus }?.kind
        val (domain, scheme) = if (fields.isEmpty()) null to null else CompatSite.resolve(site?.domain, site?.scheme, bar)
        return FoundForm(fields, domain, scheme, focusedKind)
    }

    internal class Classified(val kind: FormKind, val explicit: Boolean, val yearDigits: Int? = null)

    /** What [node] is for, or null for a field that is no part of a card or contact form. */
    internal fun <T> classify(node: FieldNode<T>): Classified? {
        if (node.htmlTag != null && node.htmlTag?.lowercase() !in setOf("input", "select", "textarea")) return null
        val htmlType = node.htmlAttributes["type"]?.lowercase()
        if (htmlType in skippedTypes) return null
        val inputClass = node.inputType and CLASS_MASK
        val variation = node.inputType and VARIATION_MASK
        if (inputClass == CLASS_TEXT && variation in setOf(TEXT_PASSWORD, TEXT_WEB_PASSWORD, TEXT_VISIBLE_PASSWORD)) return null

        // 1. What the app or page says outright
        val autocomplete = node.htmlAttributes["autocomplete"]?.lowercase()?.split(' ', '\t')?.filter { it.isNotEmpty() }.orEmpty()
        val said = (node.autofillHints.map { it.lowercase() } + autocomplete)
            .filterNot { autocompleteScopes.matches(it) }
            .firstNotNullOfOrNull { tokens[it] }
        if (said != null) return Classified(said, explicit = true)
        val predicted = chromePredictions.flatMap { node.htmlAttributes[it]?.split(',', ' ').orEmpty() }.map { it.trim().uppercase() }
        predicted.firstNotNullOfOrNull { chromeTypes[it] }?.let { (kind, digits) -> return Classified(kind, explicit = true, yearDigits = digits) }

        // 2. Words, in the name of the field and the label beside it
        val words = wordsOf(node)
        if (notIdentity.containsMatchIn(words)) return null
        val kind = byWords(node, words, htmlType, inputClass, variation) ?: return null
        return Classified(kind, explicit = false)
    }

    private fun <T> byWords(node: FieldNode<T>, words: String, htmlType: String?, inputClass: Int, variation: Int): FormKind? {
        val split = splitWords(words)
        val unique = split.toSet()
        val card = cardKind(words)
        if (card != null) return card
        // The words of a card's own field are never taken for contact details below ("name on card")
        if (words.contains("card") || words.contains("carte")) return null

        if (htmlType == "email" || (inputClass == CLASS_TEXT && variation in setOf(TEXT_EMAIL, TEXT_WEB_EMAIL)) || emailWords.containsMatchIn(words)) return FormKind.EMAIL
        if (birthWords.containsMatchIn(words)) {
            return when {
                dayWords.containsMatchIn(words) && !yearWords.containsMatchIn(words) && !monthWords.containsMatchIn(words) -> FormKind.BIRTH_DAY
                monthWords.containsMatchIn(words) && !yearWords.containsMatchIn(words) && !dayWords.containsMatchIn(words) -> FormKind.BIRTH_MONTH
                yearWords.containsMatchIn(words) && !monthWords.containsMatchIn(words) && !dayWords.containsMatchIn(words) -> FormKind.BIRTH_YEAR
                else -> FormKind.BIRTH_DATE
            }
        }
        if (htmlType == "tel" || inputClass == CLASS_PHONE || phoneWords.containsMatchIn(words)) {
            // A phone's country code is not the phone
            return if (words.contains("country") && words.contains("code") || unique.contains("pays")) null else FormKind.PHONE
        }
        if (postalWords.containsMatchIn(words) || (inputClass == CLASS_TEXT && variation == TEXT_POSTAL && !addressWords.containsMatchIn(words))) {
            return FormKind.POSTAL_CODE
        }
        if (countryWords.containsMatchIn(words)) return if (words.contains("code") && !node.isList) null else FormKind.COUNTRY
        if (cityWords.containsMatchIn(words)) return FormKind.CITY
        if (regionWords.containsMatchIn(words)) return FormKind.REGION
        if (companyWords.containsMatchIn(words)) return FormKind.COMPANY
        if (addressWords.containsMatchIn(words) || line2Words.containsMatchIn(words)) {
            return when {
                line3Words.containsMatchIn(words) -> FormKind.ADDRESS_LINE3
                line2Words.containsMatchIn(words) -> FormKind.ADDRESS_LINE2
                node.htmlTag?.lowercase() == "textarea" -> FormKind.ADDRESS_STREET
                else -> FormKind.ADDRESS_LINE1
            }
        }
        if (givenWords.containsMatchIn(words)) return FormKind.NAME_GIVEN
        if (familyWords.containsMatchIn(words)) return FormKind.NAME_FAMILY
        if (middleWords.containsMatchIn(words)) return FormKind.NAME_MIDDLE
        if (fullWords.containsMatchIn(words)) return FormKind.NAME_FULL
        if (unique.isNotEmpty() && unique.all { it in prefixWords }) return FormKind.NAME_PREFIX
        if (unique == setOf("name")) return FormKind.NAME_FULL
        if (unique == setOf("nom")) return FormKind.NAME_FAMILY
        if (inputClass == CLASS_TEXT && variation == TEXT_PERSON_NAME && unique.isEmpty()) return FormKind.NAME_FULL
        return null
    }

    /** The card field the words name, or null. A holder's words are read before a number's, whose own contain "card". */
    private fun cardKind(words: String): FormKind? {
        if (cvvWords.containsMatchIn(words)) return FormKind.CARD_CVV
        if (holderWords.containsMatchIn(words)) return FormKind.CARD_HOLDER
        if (expiryWords.containsMatchIn(words)) {
            val month = monthWords.containsMatchIn(words)
            val year = yearWords.containsMatchIn(words)
            return when {
                month && !year -> FormKind.CARD_EXPIRY_MONTH
                year && !month -> FormKind.CARD_EXPIRY_YEAR
                else -> FormKind.CARD_EXPIRY
            }
        }
        if (numberWords.containsMatchIn(words) && !notPaymentCards.containsMatchIn(words)) return FormKind.CARD_NUMBER
        return null
    }

    /** What a field says of itself, lowercased, without accents: its id, hint, what a screen reader reads, and its name, id and labels on the web. */
    private fun <T> wordsOf(node: FieldNode<T>): String {
        val text = listOfNotNull(
            node.idEntry,
            node.hint,
            node.contentDescription,
            node.htmlAttributes["name"],
            node.htmlAttributes["id"],
            node.htmlAttributes["placeholder"],
            node.htmlAttributes["aria-label"],
            node.htmlAttributes["label"],
        ).joinToString(" ")
        // camelCase and snake_case read as separate words, as the code finder reads them
        val spaced = text.split(wordBreak).filter { it.isNotEmpty() }.joinToString(" ")
        return plain(spaced)
    }

    private fun splitWords(words: String): List<String> = words.split(' ').filter { it.isNotEmpty() }

    /** Lowercase, with the accents taken off: `Prénom` is `prenom`. */
    internal fun plain(text: String): String = Normalizer.normalize(text, Normalizer.Form.NFD).replace(Regex("\\p{Mn}+"), "").lowercase()
}

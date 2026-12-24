package com.arsslensoft.klavidor.autofill

import java.util.Locale

/** What goes into a field: text, or for a list the option at [index]. */
sealed class FormValue {
    data class Text(val text: String) : FormValue() {
        // Never the text, should a value end up in a log.
        override fun toString() = "Text(${text.length} characters)"
    }

    data class Option(val index: Int) : FormValue()
}

/**
 * Works out what each field of a card or identity form takes from the card or identity filled:
 * the expiry as the form wants it (one field, or a month and a year, of two or four digits, as a
 * list or as text), a birthday in the form's order, a country as its name or its code. Free of
 * Android classes, so the JVM tests hold it.
 */
object FormValues {
    private val monthNames = listOf(
        listOf("january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"),
        listOf("janvier", "fevrier", "mars", "avril", "mai", "juin", "juillet", "aout", "septembre", "octobre", "novembre", "decembre"),
    )

    // ─── Cards ─────────────────────────────────────────────────────────────────

    /** The value [card] gives [field], or null when the card has nothing for it. */
    fun card(card: CardEntry, field: FormField<*>): FormValue? = when (field.kind) {
        FormKind.CARD_NUMBER -> card.number?.let { FormValue.Text(it) }
        FormKind.CARD_HOLDER -> card.cardholder?.let { FormValue.Text(it) }
        FormKind.CARD_CVV -> card.code?.let { FormValue.Text(it) }
        FormKind.CARD_EXPIRY -> expiry(card.expMonth, card.expYear, field)?.let { FormValue.Text(it) }
        FormKind.CARD_EXPIRY_MONTH -> card.expMonth?.let { month(it, field) }
        FormKind.CARD_EXPIRY_YEAR -> card.expYear?.let { year(it, field) }
        else -> null
    }

    /** `05/29`, `05/2029`, `0529` or `05 / 29`: the form's own hint and room decide the length of the year and the separator. */
    fun expiry(month: Int?, year: Int?, field: FormField<*>): String? {
        if (month == null || year == null) return null
        val digits = yearDigits(field, default = 2)
        val y = if (digits == 2) (year % 100).toString().padStart(2, '0') else year.toString()
        val m = month.toString().padStart(2, '0')
        val hint = field.hint.orEmpty()
        val separator = Regex("(?i)m{1,2}(\\s*[/.\\-]\\s*)[ya]{2,4}").find(hint)?.groupValues?.get(1) ?: "/"
        val room = field.maxLength
        val candidates = listOf("$m$separator$y", "$m${separator.trim()}$y", "$m$y")
        // The first that fits: 1 to 5 characters for `MM/YY`, 4 for `MMYY`, 7 for `MM/YYYY`
        return candidates.firstOrNull { room <= 0 || it.length <= room } ?: candidates.last()
    }

    /** A month in a list of months, or as one or two digits. */
    fun month(month: Int, field: FormField<*>): FormValue? {
        if (field.isList) return option(field.options) { optionIsMonth(it, month) }
        return FormValue.Text(if (field.maxLength == 1) month.toString() else month.toString().padStart(2, '0'))
    }

    /** A year in a list of years, or as two or four digits. */
    fun year(year: Int, field: FormField<*>): FormValue? {
        if (field.isList) {
            return option(field.options) { text ->
                val found = Regex("\\d{2,4}").find(text)?.value?.toIntOrNull()
                found == year || (found != null && found < 100 && found == year % 100)
            }
        }
        val digits = yearDigits(field, default = 4)
        return FormValue.Text(if (digits == 2) (year % 100).toString().padStart(2, '0') else year.toString())
    }

    private fun yearDigits(field: FormField<*>, default: Int): Int {
        field.yearDigits?.let { return it }
        val hint = field.hint.orEmpty().lowercase()
        return when {
            Regex("y{4}|a{4}|j{4}").containsMatchIn(hint) -> 4
            Regex("(?<![a-z])(?:yy|aa)(?![a-z])").containsMatchIn(hint) -> 2
            field.maxLength == 2 -> 2
            field.maxLength == 4 && field.kind == FormKind.CARD_EXPIRY_YEAR -> 4
            // A combined field: `MM/YYYY` is 7 or `MMYYYY` is 6 characters; `MM/YY` is 5 and `MMYY` is 4
            field.kind == FormKind.CARD_EXPIRY && field.maxLength in 6..7 -> 4
            field.kind == FormKind.CARD_EXPIRY && field.maxLength in 1..5 -> 2
            else -> default
        }
    }

    // ─── Identities ────────────────────────────────────────────────────────────

    /** The value [identity] gives [field], or null when it has nothing for it. [locale] names a country filled as text. */
    fun identity(identity: IdentityEntry, field: FormField<*>, locale: Locale = Locale.getDefault()): FormValue? {
        val address = identity.address
        return when (field.kind) {
            FormKind.NAME_PREFIX -> text(identity.title)
            FormKind.NAME_FULL -> text(identity.fullName ?: identity.name)
            FormKind.NAME_GIVEN -> text(identity.givenName)
            FormKind.NAME_MIDDLE -> text(identity.middleName)
            FormKind.NAME_FAMILY -> text(identity.familyName)
            FormKind.EMAIL -> text(identity.email)
            FormKind.PHONE -> text(identity.phone)
            FormKind.COMPANY -> text(identity.company)
            FormKind.ADDRESS_STREET -> address?.lines?.takeIf { it.isNotEmpty() }?.joinToString(", ")?.let { FormValue.Text(it) }
            FormKind.ADDRESS_LINE1 -> text(address?.lines?.getOrNull(0))
            FormKind.ADDRESS_LINE2 -> text(address?.lines?.getOrNull(1))
            FormKind.ADDRESS_LINE3 -> text(address?.lines?.getOrNull(2))
            FormKind.CITY -> text(address?.city)
            FormKind.POSTAL_CODE -> text(address?.postalCode)
            FormKind.REGION -> address?.region?.takeIf { it.isNotBlank() }?.let { region ->
                if (field.isList) option(field.options) { sameWords(it, region) } else FormValue.Text(region)
            }
            FormKind.COUNTRY -> address?.country?.takeIf { it.isNotBlank() }?.let { country(it, field, locale) }
            FormKind.BIRTH_DATE -> identity.birthDate?.takeIf { it.isNotBlank() }?.let { FormValue.Text(birthDate(it, field)) }
            FormKind.BIRTH_DAY -> birth(identity.birthDate)?.third?.let { day ->
                if (field.isList) option(field.options) { Regex("\\d+").find(it)?.value?.toIntOrNull() == day } else FormValue.Text(pad(day, field))
            }
            FormKind.BIRTH_MONTH -> birth(identity.birthDate)?.second?.let { month(it, field) }
            FormKind.BIRTH_YEAR -> birth(identity.birthDate)?.first?.let { year(it, field) }
            else -> null
        }
    }

    /** A country given as `FR` or as a name, as a form takes it: its code when the form has room for two characters, else its name. */
    fun country(country: String, field: FormField<*>, locale: Locale = Locale.getDefault()): FormValue? {
        val code = isoCode(country)
        if (field.isList) {
            val names = if (code != null) {
                listOf(code, Locale("", code).getDisplayCountry(Locale.ENGLISH), Locale("", code).getDisplayCountry(Locale.FRENCH), Locale("", code).getDisplayCountry(locale))
            } else {
                listOf(country)
            }
            // A code matches whole (`FR`); a name matches the option's words (`France`, `FR - France`)
            return option(field.options) { text -> names.any { name -> name.isNotBlank() && text.trim().equals(name, ignoreCase = true) } }
                ?: option(field.options) { text -> names.any { name -> name.isNotBlank() && sameWords(text, name) } }
        }
        if (code == null) return FormValue.Text(country)
        if (field.maxLength == 2) return FormValue.Text(code)
        return FormValue.Text(Locale("", code).getDisplayCountry(locale).ifBlank { country })
    }

    /** The two-letter country code [text] is, or the one of the country it names in English or French; null for neither. */
    fun isoCode(text: String): String? {
        val trimmed = text.trim()
        if (Regex("^[A-Za-z]{2}$").matches(trimmed) && trimmed.uppercase() in Locale.getISOCountries()) return trimmed.uppercase()
        val wanted = FormFinder.plain(trimmed)
        if (wanted.isEmpty()) return null
        return Locale.getISOCountries().firstOrNull { code ->
            listOf(Locale.ENGLISH, Locale.FRENCH).any { FormFinder.plain(Locale("", code).getDisplayCountry(it)) == wanted }
        }
    }

    /** A birthday `yyyy-mm-dd` in the order and with the separator the form's hint shows (`dd/mm/yyyy`), ISO when it shows none. */
    fun birthDate(iso: String, field: FormField<*>): String {
        val (year, month, day) = birth(iso) ?: return iso
        if (field.htmlType == "date") return iso
        val hint = field.hint.orEmpty().lowercase()
        val parts = Regex("([dj]{1,2})|(m{1,2})|([ya]{2,4})").findAll(hint).map { it.value }.toList()
        if (parts.size != 3) return iso
        val separator = Regex("[dmyaj]+([^dmyaj]*)[dmyaj]+").find(hint)?.groupValues?.get(1).orEmpty()
        return parts.joinToString(separator) { part ->
            when (part.first()) {
                'd', 'j' -> day.toString().padStart(part.length.coerceAtLeast(2), '0')
                'm' -> month.toString().padStart(part.length.coerceAtLeast(2), '0')
                else -> if (part.length == 2) (year % 100).toString().padStart(2, '0') else year.toString()
            }
        }
    }

    /** The year, month and day of `yyyy-mm-dd`, or null for anything else. */
    fun birth(iso: String?): Triple<Int, Int, Int>? {
        val match = Regex("^(\\d{4})-(\\d{2})-(\\d{2})$").find(iso?.trim().orEmpty()) ?: return null
        val (y, m, d) = match.destructured
        val month = m.toInt()
        val day = d.toInt()
        if (month !in 1..12 || day !in 1..31) return null
        return Triple(y.toInt(), month, day)
    }

    // ─── Helpers ───────────────────────────────────────────────────────────────

    private fun text(value: String?): FormValue? = value?.takeIf { it.isNotBlank() }?.let { FormValue.Text(it) }

    private fun pad(number: Int, field: FormField<*>) = if (field.maxLength == 1) number.toString() else number.toString().padStart(2, '0')

    /** The index of the first option [matches], or null when none does. */
    private fun option(options: List<String>, matches: (String) -> Boolean): FormValue? =
        options.indexOfFirst(matches).takeIf { it >= 0 }?.let { FormValue.Option(it) }

    private fun optionIsMonth(text: String, month: Int): Boolean {
        val digits = Regex("\\d+").find(text)?.value?.toIntOrNull()
        if (digits != null) return digits == month
        val letters = FormFinder.plain(text).filter { it.isLetter() }
        if (letters.length < 3) return false
        return monthNames.any { names -> names[month - 1].startsWith(letters) || letters.startsWith(names[month - 1]) }
    }

    /**
     * Whether an option's [text] names [name]: the same words, without case, accents or punctuation, as
     * a whole or as one part of it (`FR - France`, `France (FR)`).
     */
    private fun sameWords(text: String, name: String): Boolean {
        fun words(value: String) = FormFinder.plain(value).split(Regex("[^\\p{L}\\p{N}]+")).filter { it.isNotEmpty() }
        val wanted = words(name)
        if (wanted.isEmpty()) return false
        val parts = listOf(text) + text.split(Regex("\\s[-\u2013\u2014]\\s|[/(),]"))
        return parts.any { part ->
            val found = words(part)
            found.isNotEmpty() && (found == wanted || found.joinToString("") == wanted.joinToString(""))
        }
    }
}

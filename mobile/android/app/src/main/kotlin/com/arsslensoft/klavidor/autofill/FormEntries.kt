package com.arsslensoft.klavidor.autofill

import org.json.JSONArray
import org.json.JSONObject

// The cards and identities of the autofill copy and index (lib/features/autofill/autofill_copy.dart:
// `AutofillCard`, `AutofillIdentity`). A copy or index without `cards` or `identities` holds none,
// as every one written before them; the version stays. Free of Android classes, as CopyFormat is.

/**
 * One card of a vault's copy, with its [number] and [code], or of its index, without them but
 * with [lastFour]. [expMonth] is 1 to 12 and [expYear] four digits.
 */
class CardEntry(
    val vault: String,
    val id: String,
    val name: String,
    val cardholder: String? = null,
    val number: String? = null,
    val brand: String? = null,
    val expMonth: Int? = null,
    val expYear: Int? = null,
    val code: String? = null,
    lastFour: String? = null,
) {
    /** The last four digits of the number, or what the index kept of them. */
    val lastFour: String? = lastFour ?: number?.takeIf { it.isNotEmpty() }?.let { if (it.length <= 4) it else it.substring(it.length - 4) }

    /** What a suggestion shows of the card: `•••• 1234`, with the brand before it when there is one. */
    val masked: String
        get() {
            val tail = lastFour?.let { "•••• $it" }.orEmpty()
            return listOfNotNull(brand?.takeIf { it.isNotBlank() }, tail.takeIf { it.isNotEmpty() }).joinToString(" ")
        }

    // Never the number or the code, should an entry end up in a log.
    override fun toString() = "CardEntry($vault, $id, $name)"
}

/** The postal address of an identity. */
class AddressEntry(
    val lines: List<String> = emptyList(),
    val city: String? = null,
    val region: String? = null,
    val postalCode: String? = null,
    val country: String? = null,
)

/** One identity of a vault's copy, with its details, or of its index, with its [name] alone. */
class IdentityEntry(
    val vault: String,
    val id: String,
    val name: String,
    val title: String? = null,
    val givenName: String? = null,
    val middleName: String? = null,
    val familyName: String? = null,
    val company: String? = null,
    val email: String? = null,
    val phone: String? = null,
    val birthDate: String? = null,
    val address: AddressEntry? = null,
) {
    /** The given, middle and family names in order, or null when none is set. */
    val fullName: String?
        get() = listOf(givenName, middleName, familyName).mapNotNull { it?.trim()?.takeIf(String::isNotEmpty) }.joinToString(" ").ifEmpty { null }

    // Never the details, should an entry end up in a log.
    override fun toString() = "IdentityEntry($vault, $id, $name)"
}

object FormFormat {
    /**
     * The cards of a vault's copy, or of its index. An entry without its id is left out rather
     * than the whole copy. Throws [UnsupportedFormatException] for another version.
     */
    fun parseCards(json: String): List<CardEntry> {
        val root = JSONObject(json)
        checkVersion(root)
        val vault = root.getString("vault")
        return root.optJSONArray("cards")?.objects().orEmpty().mapNotNull { c ->
            CardEntry(
                vault = vault,
                id = c.text("id") ?: return@mapNotNull null,
                name = c.text("name").orEmpty(),
                cardholder = c.text("cardholder"),
                number = c.text("number"),
                brand = c.text("brand"),
                expMonth = c.optInt("expMonth", 0).takeIf { it in 1..12 },
                expYear = c.optInt("expYear", 0).takeIf { it in 1000..9999 },
                code = c.text("code"),
                lastFour = c.text("lastFour"),
            )
        }
    }

    /** The identities of a vault's copy, or of its index. Throws [UnsupportedFormatException] for another version. */
    fun parseIdentities(json: String): List<IdentityEntry> {
        val root = JSONObject(json)
        checkVersion(root)
        val vault = root.getString("vault")
        return root.optJSONArray("identities")?.objects().orEmpty().mapNotNull { i ->
            val address = i.optJSONObject("address")?.let { a ->
                AddressEntry(
                    lines = (a.opt("lines") as? JSONArray)?.let { lines -> (0 until lines.length()).mapNotNull { (lines.opt(it) as? String)?.takeIf(String::isNotBlank) } }.orEmpty(),
                    city = a.text("city"),
                    region = a.text("region"),
                    postalCode = a.text("postalCode"),
                    country = a.text("country"),
                )
            }
            IdentityEntry(
                vault = vault,
                id = i.text("id") ?: return@mapNotNull null,
                name = i.text("name").orEmpty(),
                title = i.text("title"),
                givenName = i.text("givenName"),
                middleName = i.text("middleName"),
                familyName = i.text("familyName"),
                company = i.text("company"),
                email = i.text("email"),
                phone = i.text("phone"),
                birthDate = i.text("birthDate"),
                address = address,
            )
        }
    }

    /** Whether an index holds cards, as it does while the vault's cards are on; one this version can't read holds none. */
    fun holdsCards(index: String): Boolean = try {
        parseCards(index).isNotEmpty()
    } catch (_: Exception) {
        false
    }

    /** Whether an index holds identities, as it does while the vault's identities are on. */
    fun holdsIdentities(index: String): Boolean = try {
        parseIdentities(index).isNotEmpty()
    } catch (_: Exception) {
        false
    }

    private fun checkVersion(root: JSONObject) {
        val v = root.optInt("v", -1)
        if (v != FORMAT_VERSION) throw UnsupportedFormatException("Format $v isn't $FORMAT_VERSION")
    }

    private fun JSONObject.text(key: String): String? = (opt(key) as? String)?.ifEmpty { null }

    private fun JSONArray.objects(): List<JSONObject> = (0 until length()).mapNotNull { optJSONObject(it) }
}

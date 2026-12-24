package com.arsslensoft.klavidor.autofill

import android.content.Context
import android.os.Build
import androidx.annotation.RequiresApi
import java.io.File
import javax.crypto.Cipher
import org.json.JSONObject

/**
 * Deletes [files], folders with what is in them, and says whether nothing of them is left. Deleting fails without a word,
 * and an erase has to know.
 */
internal fun removedAll(vararg files: File): Boolean {
    files.forEach { it.deleteRecursively() }
    return files.none { it.exists() }
}

/**
 * The files autofill reads, in `noBackupFilesDir/autofill`, out of Android's backups: the key
 * they're sealed to stays on this phone, so a restored copy could never be opened.
 *
 * For each vault:
 * - `<vault>.copy`: the copy the app wrote, sealed to [AutofillKey].
 * - `<vault>.index.json`: ids, issuers and domains, in the clear, while the vault names services in suggestions.
 * - `<vault>.picks`: the remembered picks, one sealed line each, appended without opening the others.
 * - `<vault>.picks.json`: the same picks in the clear, for suggestions: a code's only beside an index that names
 *   accounts, a login's beside one that holds the logins.
 * - `<vault>.nocodes`: empty, beside a copy that holds passkeys and no codes.
 * - `<vault>.index.json` also names the vault's cards (name, brand, last four digits) and identities (name) while
 *   they are on; their details are in the copy alone.
 * - `breached.json`: the domains of sites whose breach took passwords, for the warning at fill time ([BreachedSites]).
 * - `<vault>.takes.json`: what the app lets the phone do with the vault besides filling it
 *   ([VaultTakes]): save passkeys, save logins, suggest passwords. A vault written before passwords
 *   has none, and its inbox key means passkeys alone.
 *
 * While a vault's passkeys are on, its copy and index hold them too, and `created/<vault>` the
 * passkeys the provider made since ([com.arsslensoft.klavidor.passkeys.PasskeyStore]); while its passwords
 * are on, its logins, with their passwords in the copy alone.
 */
@RequiresApi(Build.VERSION_CODES.O)
class AutofillStore internal constructor(private val dir: File) {
    constructor(context: Context) : this(File(context.noBackupFilesDir, "autofill"))

    private fun file(vault: String, suffix: String): File {
        require(validVault.matches(vault)) { "Not a vault id: $vault" }
        return File(dir, "$vault$suffix")
    }

    /** The vaults that have a copy. */
    fun vaults(): List<String> = dir.listFiles()?.map { it.name }?.filter { it.endsWith(COPY) }?.map { it.removeSuffix(COPY) }?.sorted().orEmpty()

    fun hasCopies(): Boolean = vaults().isNotEmpty()

    /** Whether any vault's copy has codes to fill: not one written for its passkeys or logins alone. */
    fun fillsCodes(): Boolean = vaults().any { !file(it, NO_CODES).exists() }

    /** Whether any vault fills passwords: its index holds its logins while its passwords are on. */
    fun fillsLogins(): Boolean = vaults().any { vault ->
        val index = file(vault, INDEX)
        index.exists() && CopyFormat.holdsLogins(index.readText())
    }

    /**
     * Whether a login form is worth reading: a vault fills passwords, or saves the ones forms send or
     * suggests new ones, which a vault with no login yet does too, or it could never take its first.
     */
    fun readsLoginForms(): Boolean = fillsLogins() || vaults().any { takesLogins(it) || suggestsPasswords(it) }

    /** Whether any vault's index holds cards to offer on payment forms. */
    fun fillsCards(): Boolean = vaults().any { vault ->
        val index = file(vault, INDEX)
        index.exists() && FormFormat.holdsCards(index.readText())
    }

    /** Whether any vault's index holds identities to offer on contact and address forms. */
    fun fillsIdentities(): Boolean = vaults().any { vault ->
        val index = file(vault, INDEX)
        index.exists() && FormFormat.holdsIdentities(index.readText())
    }

    /** Whether the phone may save the cards and identities forms send to [vault], given it has an inbox key. */
    fun takesForms(vault: String): Boolean = takes(vault)?.forms ?: false

    /** What the app lets the phone do with [vault]; null for a vault written before passwords, or with no copy. */
    fun takes(vault: String): VaultTakes? = file(vault, TAKES).takeIf { it.exists() }?.let { VaultTakes.parse(it.readText()) }

    /**
     * Whether the phone may save [vault]'s passkeys, given it has an inbox key: as the app said,
     * or, for a vault written before passwords, always, since its inbox key meant passkeys alone.
     */
    fun takesPasskeys(vault: String): Boolean = takes(vault)?.passkeys ?: true

    /** Whether the phone may save the logins forms send to [vault], given it has an inbox key. */
    fun takesLogins(vault: String): Boolean = takes(vault)?.logins ?: false

    /** Whether a strong password is suggested on [vault]'s sign-up forms. */
    fun suggestsPasswords(vault: String): Boolean = takes(vault)?.suggest ?: false

    /** When the app last wrote [vault]'s copy, which it does each time the vault is opened, or null for none. */
    fun lastWritten(vault: String): Long? = file(vault, COPY).takeIf { it.exists() }?.lastModified()

    /** Whether the hardware key and its wrapped DEK are present and still valid. */
    fun isValid(): Boolean = AutofillKey.isValid(dir)

    /** Ensures a valid hardware key and wrapped DEK exist, wiping stale copies first if invalidated. */
    fun ensureKey() {
        if (!AutofillKey.isValid(dir)) {
            // What stays of the old files opens with no key, and doesn't keep a new one from being made
            removeAll()
            AutofillKey.create(dir)
        }
    }

    /** Initializes a `CryptoObject` decrypt cipher for the hardware key. */
    fun decrypter(): Cipher = AutofillKey.decrypter()

    /** Unwraps the single DEK using the `CryptoObject`-authorized [cipher]. */
    fun unlockDek(cipher: Cipher): AutofillDek = AutofillKey.unlockDek(dir, cipher)

    /**
     * Seals [copy] to the DEK public key, making the hardware key and DEK first, and writes it with
     * [index], or removes the index, and with [takes], or removes them for an app that sent none.
     */
    fun writeVault(vault: String, copy: String, index: String?, takes: VaultTakes? = null) {
        ensureKey()
        dir.mkdirs()
        writeAtomically(file(vault, COPY), AutofillKey.seal(dir, copy.toByteArray()))
        // Marks a copy for passkeys alone, which the code service leaves out; one from before passkeys has no mark
        val noCodes = file(vault, NO_CODES)
        if (CopyFormat.fillsCodes(copy)) noCodes.delete() else noCodes.writeText("")
        if (index == null) {
            file(vault, INDEX).delete()
            file(vault, PLAIN_PICKS).delete()
        } else {
            writeAtomically(file(vault, INDEX), index)
            keepNamedPicks(vault, copy, index)
        }
        if (takes == null) file(vault, TAKES).delete() else writeAtomically(file(vault, TAKES), takes.toJson())
    }

    /** Removes the vault's files; false when one is still there. */
    fun removeVault(vault: String): Boolean =
        removedAll(*listOf(COPY, INDEX, PICKS, PLAIN_PICKS, NO_CODES, TAKES, RENAMES).map { file(vault, it) }.toTypedArray())

    /**
     * Items of [vault] were given new ids, old to new. The sealed picks can't be rewritten without the key, so the ids
     * are kept, in the clear as they name nothing but themselves, until the picks are next opened and say the new ones
     * ([openWith]).
     */
    fun renameIds(vault: String, ids: Map<String, String>) {
        dir.mkdirs()
        if (file(vault, PICKS).exists()) {
            // A pick not rewritten yet names its item by the oldest id, so what is kept for that one stands
            val all = ids + renames(vault).mapValues { ids[it.value] ?: it.value }
            writeAtomically(file(vault, RENAMES), JSONObject(all).toString())
        }
        val plain = file(vault, PLAIN_PICKS)
        if (!plain.exists()) return
        runCatching {
            val picks = CopyFormat.parsePlainPicks(vault, plain.readText())
            writeAtomically(plain, CopyFormat.plainPicks(picks.map { it.copy(account = ids[it.account] ?: it.account) }))
        }
    }

    private fun renames(vault: String): Map<String, String> = runCatching {
        val json = JSONObject(file(vault, RENAMES).readText())
        json.keys().asSequence().associateWith { json.getString(it) }
    }.getOrDefault(emptyMap())

    /** Every vault's files and the key, which goes even when a file stays; false when one is still there. */
    fun removeAll(): Boolean {
        val gone = removedAll(dir)
        AutofillKey.delete()
        return gone
    }

    /** What suggestions may show before biometrics: the indexes and their plain picks. */
    fun suggestions(): Pair<List<IndexAccount>, List<Pick>> {
        val accounts = mutableListOf<IndexAccount>()
        val picks = mutableListOf<Pick>()
        for (vault in vaults()) {
            val index = file(vault, INDEX)
            if (!index.exists()) continue
            try {
                accounts += CopyFormat.parseIndex(index.readText())
                val plain = file(vault, PLAIN_PICKS)
                if (plain.exists()) picks += CopyFormat.parsePlainPicks(vault, plain.readText())
            } catch (_: Exception) {
                // Another version's index: the app writes it again when opened.
            }
        }
        return accounts to picks
    }

    /** What every vault's copy and picks hold, once opened. */
    class Opened(
        val accounts: List<CopyAccount>,
        val logins: List<LoginEntry>,
        val picks: List<Pick>,
        val cards: List<CardEntry> = emptyList(),
        val identities: List<IdentityEntry> = emptyList(),
    )

    /** Every vault's copy and picks, opened using a `CryptoObject`-authorized [cipher] off the main thread. */
    fun open(cipher: Cipher): Opened = unlockDek(cipher).use { dek -> openWith(dek) }

    /**
     * Every vault's copy and picks, opened with [dek], compacting any duplicate or oversized `.picks` files, and saying in
     * them the new ids of items given one. A copy that won't open is left out; when none of them decrypts, the key doesn't
     * open them and its error is thrown.
     */
    fun openWith(dek: AutofillDek): Opened {
        val accounts = mutableListOf<CopyAccount>()
        val logins = mutableListOf<LoginEntry>()
        val picks = mutableListOf<Pick>()
        val cards = mutableListOf<CardEntry>()
        val identities = mutableListOf<IdentityEntry>()
        var decrypted = false
        var failure: Exception? = null
        for (vault in vaults()) {
            // One vault's damaged copy mustn't stop AutoFill for the others
            val copy = try {
                String(dek.open(file(vault, COPY).readText()))
            } catch (e: Exception) {
                failure = e
                continue
            }
            decrypted = true
            try {
                // All read before any is added, so a copy that fails halfway adds nothing
                val codes = CopyFormat.parseCopy(copy)
                val passwords = CopyFormat.parseLogins(copy)
                val payments = FormFormat.parseCards(copy)
                val people = FormFormat.parseIdentities(copy)
                accounts += codes
                logins += passwords
                cards += payments
                identities += people
            } catch (_: Exception) {
                continue
            }
            val sealed = file(vault, PICKS)
            if (sealed.exists()) {
                val rawLines = sealed.readLines().filter { it.isNotBlank() }
                val decoded = rawLines.mapNotNull { line ->
                    try {
                        Pick.parse(vault, String(dek.open(line)))
                    } catch (_: Exception) {
                        null
                    }
                }
                val renamed = renames(vault)
                val compacted = compactPicks(decoded.map { it.copy(account = renamed[it.account] ?: it.account) })
                picks += compacted
                if (renamed.isNotEmpty() || compacted.size < rawLines.size) {
                    runCatching {
                        if (compacted.isEmpty()) {
                            sealed.delete()
                        } else {
                            writeAtomically(sealed, compacted.joinToString("\n", postfix = "\n") { dek.seal(it.toJson().toByteArray()) })
                        }
                        // The picks say the new ids now. Kept, the ids would send a pick made later for an old one, which
                        // may be an item again, to the other item
                        if (renames(vault) == renamed) file(vault, RENAMES).delete()
                    }
                }
            }
        }
        if (!decrypted) failure?.let { throw it }
        return Opened(accounts, logins, picks, cards, identities)
    }

    /** The passkeys of every vault's index, without keys: what the passkey provider offers before biometrics. */
    fun indexPasskeys(): List<PasskeyEntry> = vaults().flatMap { vault ->
        val index = file(vault, INDEX)
        try {
            if (index.exists()) CopyFormat.parsePasskeys(index.readText()) else emptyList()
        } catch (_: Exception) {
            // Another version's index: the app writes it again when opened.
            emptyList()
        }
    }

    /** The logins of every vault's index, without passwords: what suggestions name before biometrics. */
    fun indexLogins(): List<LoginEntry> = vaults().flatMap { vault ->
        val index = file(vault, INDEX)
        try {
            if (index.exists()) CopyFormat.parseLogins(index.readText()) else emptyList()
        } catch (_: Exception) {
            // Another version's index: the app writes it again when opened.
            emptyList()
        }
    }

    /** The cards of every vault's index, without numbers: what suggestions name before biometrics. */
    fun indexCards(): List<CardEntry> = vaults().flatMap { vault ->
        val index = file(vault, INDEX)
        try {
            if (index.exists()) FormFormat.parseCards(index.readText()) else emptyList()
        } catch (_: Exception) {
            // Another version's index: the app writes it again when opened.
            emptyList()
        }
    }

    /** The identities of every vault's index, by name alone. */
    fun indexIdentities(): List<IdentityEntry> = vaults().flatMap { vault ->
        val index = file(vault, INDEX)
        try {
            if (index.exists()) FormFormat.parseIdentities(index.readText()) else emptyList()
        } catch (_: Exception) {
            emptyList()
        }
    }

    /** The domains of the sites a breach took passwords from, as the app last wrote them; none before it did. */
    fun breachedSites(): BreachedSites = BreachedSites.read(File(dir, BREACHED))

    /** Keeps [domains], the breach list's, for the warning at fill time. Public data, so in the clear. */
    fun writeBreachedSites(domains: List<String>) {
        dir.mkdirs()
        writeAtomically(File(dir, BREACHED), BreachedSites.toJson(domains))
    }

    /** The passkeys of [vault]'s copy, with their keys, opened with [dek]. */
    fun openPasskeys(vault: String, dek: AutofillDek): List<PasskeyEntry> {
        val copy = file(vault, COPY)
        if (!copy.exists()) return emptyList()
        return CopyFormat.parsePasskeys(String(dek.open(copy.readText())))
    }

    /**
     * Keeps in the clear only the picks [index] may name: all of them while it names accounts; while
     * it holds logins alone, a login's, not a code's, whose ids [copy] holds; none otherwise.
     */
    private fun keepNamedPicks(vault: String, copy: String, index: String) {
        val plain = file(vault, PLAIN_PICKS)
        when {
            CopyFormat.namesAccounts(index) -> Unit
            // An index for passkeys alone: the vault no longer names services, so its picks stay sealed
            !CopyFormat.holdsLogins(index) || !plain.exists() -> plain.delete()
            else -> try {
                val codes = CopyFormat.parseCopy(copy).map { it.id }.toSet()
                val kept = CopyFormat.parsePlainPicks(vault, plain.readText()).filter { it.account !in codes }
                if (kept.isEmpty()) plain.delete() else writeAtomically(plain, CopyFormat.plainPicks(kept))
            } catch (_: Exception) {
                plain.delete()
            }
        }
    }

    /**
     * Remembers [pick], sealed, and in the clear too while its vault names it in suggestions: a
     * code's while the vault names services, a [login]'s while its passwords are on. Bounds the
     * file to the most recent [MAX_PICKS] entries so `.picks` cannot grow unbounded.
     */
    fun remember(pick: Pick, login: Boolean = false) {
        dir.mkdirs()
        val picksFile = file(pick.vault, PICKS)
        val existing = if (picksFile.exists()) picksFile.readLines().filter { it.isNotBlank() } else emptyList()
        val nextLine = AutofillKey.seal(dir, pick.toJson().toByteArray())
        val trimmed = (existing + nextLine).takeLast(MAX_PICKS)
        writeAtomically(picksFile, trimmed.joinToString("\n", postfix = "\n"))
        val index = file(pick.vault, INDEX).takeIf { it.exists() }?.readText() ?: return
        if (!CopyFormat.namesAccounts(index) && !(login && CopyFormat.holdsLogins(index))) return
        val plain = file(pick.vault, PLAIN_PICKS)
        val known = try {
            if (plain.exists()) CopyFormat.parsePlainPicks(pick.vault, plain.readText()) else emptyList()
        } catch (_: Exception) {
            emptyList()
        }
        writeAtomically(plain, CopyFormat.plainPicks(compactPicks(known + pick)))
    }

    private fun writeAtomically(target: File, text: String) {
        val temp = File(target.parentFile, "${target.name}.tmp")
        temp.writeText(text)
        if (!temp.renameTo(target)) {
            temp.delete()
            throw java.io.IOException("Couldn't write ${target.name}")
        }
    }

    companion object {
        const val MAX_PICKS = 200
        private const val COPY = ".copy"
        private const val INDEX = ".index.json"
        private const val PICKS = ".picks"
        private const val PLAIN_PICKS = ".picks.json"
        private const val NO_CODES = ".nocodes"
        private const val TAKES = ".takes.json"
        private const val RENAMES = ".renames.json"
        private const val BREACHED = "breached.json"
        private val validVault = Regex("^[A-Za-z0-9_-]{1,64}$")

        /** Deduplicates [picks] by `(target, account)` keeping the newest occurrence, capped at [limit]. */
        fun compactPicks(picks: List<Pick>, limit: Int = MAX_PICKS): List<Pick> {
            val latest = LinkedHashMap<Pair<Target, String>, Pick>()
            for (pick in picks) {
                val key = pick.target to pick.account
                latest.remove(key)
                latest[key] = pick
            }
            val list = latest.values.toList()
            return if (list.size > limit) list.takeLast(limit) else list
        }
    }
}

package com.arsslensoft.klavidor.autofill

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.service.autofill.Dataset
import android.text.Editable
import android.text.TextWatcher
import android.view.LayoutInflater
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.autofill.AutofillId
import android.view.autofill.AutofillManager
import android.view.autofill.AutofillValue
import android.widget.BaseAdapter
import android.widget.Button
import android.widget.CheckBox
import android.widget.EditText
import android.widget.ListView
import android.widget.TextView
import android.widget.Toast
import androidx.annotation.RequiresApi
import androidx.appcompat.app.AppCompatActivity
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_STRONG
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import com.arsslensoft.klavidor.ObscuredTouches
import com.arsslensoft.klavidor.R
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import javax.crypto.Cipher

/**
 * What a Klavidor suggestion opens: the biometric prompt, then the code typed in, or in its login
 * mode the username and password (openspec: add-passwords, design decision 10), and in its card
 * and identity modes the form's fields from a card or an identity. A suggestion for
 * one account or login fills it at once, as does a site or app only one matches; otherwise the
 * screen lists them all, those that match first, with search, and can remember the pick for the
 * site or app. Before anything is filled, a site that looks like another, mixes alphabets, had a
 * breach or isn't known to be https is named, and the person fills anyway or not ([SiteCheck]). A
 * login with a linked code copies it, marked sensitive, and clears it later. Nothing is shown
 * before biometrics pass, and the screen is kept out of screenshots and the recent apps, as the
 * app is.
 */
@RequiresApi(Build.VERSION_CODES.O)
class AutofillUnlockActivity : AppCompatActivity() {
    private val worker: ExecutorService = Executors.newSingleThreadExecutor()
    private lateinit var store: AutofillStore
    private var mode = Mode.CODE
    private val forLogin get() = mode == Mode.LOGIN
    private var formFields: List<FormField<AutofillId>> = emptyList()
    private var site: SiteCheck.Site? = null
    private var linked: Set<String> = emptySet()

    /** The site a page names in an app Klavidor doesn't believe: shown as unchecked. */
    private var claimed: String? = null

    /** The "another" row, under suggestions by name: the person wants to choose, even with one match. */
    private var another = false
    private var warnings: List<HostWarning> = emptyList()
    private var warned = false
    private var pendingFocus: Runnable? = null
    private var fieldIds: List<AutofillId> = emptyList()
    private var characters = IntArray(0)
    private var usernameId: AutofillId? = null
    private var passwordId: AutofillId? = null
    private var target: Target? = null
    private var vault: String? = null
    private var chosenId: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
        setContentView(R.layout.autofill_unlock)
        ObscuredTouches.refuse(this)
        setResult(Activity.RESULT_CANCELED)
        findViewById<Button>(R.id.autofill_cancel).setOnClickListener { finish() }

        store = AutofillStore(this)
        mode = when (intent.getStringExtra(EXTRA_MODE)) {
            MODE_LOGIN -> Mode.LOGIN
            MODE_CARD -> Mode.CARD
            MODE_IDENTITY -> Mode.IDENTITY
            else -> Mode.CODE
        }
        site = intent.getStringExtra(EXTRA_HOST)?.let { host ->
            SiteCheck.Site(host, intent.getStringExtra(EXTRA_NOTICE)?.let { name -> WarningKind.entries.firstOrNull { it.name == name } })
        }
        linked = intent.getStringArrayExtra(EXTRA_LINKED)?.toSet().orEmpty()
        claimed = intent.getStringExtra(EXTRA_CLAIMED)
        another = intent.getBooleanExtra(EXTRA_ANOTHER, false)
        if (forLogin) {
            @Suppress("DEPRECATION")
            usernameId = intent.getParcelableExtra(EXTRA_USERNAME)
            @Suppress("DEPRECATION")
            passwordId = intent.getParcelableExtra(EXTRA_PASSWORD)
        } else if (mode == Mode.CARD || mode == Mode.IDENTITY) {
            formFields = FormFieldBundle.unpack(intent.getBundleExtra(EXTRA_FORM))
        } else {
            @Suppress("DEPRECATION")
            fieldIds = intent.getParcelableArrayListExtra<AutofillId>(EXTRA_IDS).orEmpty()
            characters = intent.getIntArrayExtra(EXTRA_CHARACTERS) ?: IntArray(fieldIds.size) { -1 }
        }
        target = intent.getStringExtra(EXTRA_TARGET)?.let(Target::parse)
        vault = intent.getStringExtra(EXTRA_VAULT)
        chosenId = intent.getStringExtra(EXTRA_ACCOUNT)

        when {
            when (mode) {
                Mode.LOGIN -> usernameId == null && passwordId == null
                Mode.CARD, Mode.IDENTITY -> formFields.isEmpty()
                Mode.CODE -> fieldIds.isEmpty()
            } -> finish()
            forLogin && !store.fillsLogins() -> showMessage(getString(R.string.autofill_no_logins))
            mode == Mode.CARD && !store.fillsCards() -> showMessage(getString(R.string.autofill_no_cards))
            mode == Mode.IDENTITY && !store.fillsIdentities() -> showMessage(getString(R.string.autofill_no_identities))
            mode == Mode.CODE && !store.hasCopies() -> showMessage(getString(R.string.autofill_no_codes))
            !store.isValid() -> invalidated()
            savedInstanceState == null -> prepareAndPrompt()
            else -> finish()
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) pendingFocus?.let { window.decorView.removeCallbacks(it); pendingFocus = null; it.run() }
    }

    override fun onDestroy() {
        worker.shutdownNow()
        super.onDestroy()
    }

    private fun prepareAndPrompt() {
        worker.execute {
            val cipher = try {
                store.decrypter()
            } catch (_: KeyInvalidatedException) {
                runOnUiThread { if (!isFinishing && !isDestroyed) invalidated() }
                return@execute
            } catch (_: Exception) {
                runOnUiThread {
                    if (!isFinishing && !isDestroyed) showMessage(getString(failedText()))
                }
                return@execute
            }
            runOnUiThread { if (!isFinishing && !isDestroyed) prompt(cipher) }
        }
    }

    private fun prompt(cipher: Cipher) {
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle(getString(promptTitle()))
            .setSubtitle(getString(R.string.autofill_prompt_for, targetLabel()))
            .setNegativeButtonText(getString(R.string.autofill_cancel))
            .setAllowedAuthenticators(BIOMETRIC_STRONG)
            .setConfirmationRequired(false)
            .build()
        BiometricPrompt(this, ContextCompat.getMainExecutor(this), object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                val authorized = result.cryptoObject?.cipher
                    ?: return showMessage(getString(failedText()))
                open(authorized)
            }

            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                when (errorCode) {
                    BiometricPrompt.ERROR_NEGATIVE_BUTTON, BiometricPrompt.ERROR_USER_CANCELED, BiometricPrompt.ERROR_CANCELED -> finish()
                    else -> showMessage(errString.toString())
                }
            }
        }).authenticate(info, BiometricPrompt.CryptoObject(cipher))
    }

    private fun open(authorized: Cipher) {
        worker.execute {
            val result = runCatching { store.open(authorized) }
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                result.fold(
                    onSuccess = { opened ->
                        warnings = SiteCheck.warnings(site, (opened.logins.flatMap { it.domains } + opened.accounts.flatMap { it.domains }), store.breachedSites())
                        when (mode) {
                            Mode.LOGIN -> openLogins(opened.logins, opened.picks)
                            Mode.CARD -> openCards(opened.cards)
                            Mode.IDENTITY -> openIdentities(opened.identities)
                            Mode.CODE -> openCodes(opened.accounts, opened.picks)
                        }
                    },
                    onFailure = { e ->
                        if (e is KeyInvalidatedException) {
                            invalidated()
                        } else {
                            showMessage(getString(failedText()))
                        }
                    },
                )
            }
        }
    }

    private fun openCodes(accounts: List<CopyAccount>, picks: List<Pick>) {
        val chosen = if (vault != null && chosenId != null) accounts.firstOrNull { it.vault == vault && it.id == chosenId } else null
        if (chosen != null) return fillCode(chosen, remember = false)
        val matches = Matching.matching(target, accounts, picks, { it.vault }, { it.id }, { it.domains }, linked)
        if (matches.size == 1 && !another) return fillCode(matches.single(), remember = false)
        val rows = (matches + accounts.filter { it !in matches }).map { account ->
            Row(account.name, account.label.takeIf { account.issuer.isNotEmpty() && it.isNotEmpty() }, "${account.issuer} ${account.label}") {
                fillCode(account, it)
            }
        }
        showList(
            rows,
            noMatch = matches.isEmpty(),
            search = R.string.autofill_search,
            remember = R.string.autofill_remember,
            any = R.string.autofill_choose_any,
            unknown = R.string.autofill_unknown,
            choose = R.string.autofill_choose,
        )
    }

    private fun openLogins(logins: List<LoginEntry>, picks: List<Pick>) {
        val chosen = if (vault != null && chosenId != null) logins.firstOrNull { it.vault == vault && it.id == chosenId } else null
        if (chosen != null) return fillLogin(chosen, remember = false)
        val matches = Matching.matching(target, logins, picks, { it.vault }, { it.id }, { it.domains }, linked)
        if (matches.size == 1 && !another) return fillLogin(matches.single(), remember = false)
        val rows = (matches + logins.filter { it !in matches }).map { login ->
            Row(login.name, login.username, listOfNotNull(login.name, login.username, *login.domains.toTypedArray()).joinToString(" ")) {
                fillLogin(login, it)
            }
        }
        showList(
            rows,
            noMatch = matches.isEmpty(),
            search = R.string.autofill_search_logins,
            remember = R.string.autofill_remember_login,
            any = R.string.autofill_choose_any_login,
            unknown = R.string.autofill_unknown_login,
            choose = R.string.autofill_choose_login,
        )
    }

    private fun openCards(cards: List<CardEntry>) {
        val chosen = if (vault != null && chosenId != null) cards.firstOrNull { it.vault == vault && it.id == chosenId } else null
        if (chosen != null) return fillCard(chosen)
        if (cards.size == 1) return fillCard(cards.single())
        val rows = cards.map { card ->
            Row(card.name.ifEmpty { card.masked }, card.masked.takeIf { card.name.isNotEmpty() }, listOfNotNull(card.name, card.brand, card.lastFour).joinToString(" ")) { fillCard(card) }
        }
        showList(rows, noMatch = false, search = R.string.autofill_search_cards, remember = 0, any = R.string.autofill_choose_card, unknown = R.string.autofill_choose_card, choose = R.string.autofill_choose_card)
    }

    private fun openIdentities(identities: List<IdentityEntry>) {
        val chosen = if (vault != null && chosenId != null) identities.firstOrNull { it.vault == vault && it.id == chosenId } else null
        if (chosen != null) return fillIdentity(chosen)
        if (identities.size == 1) return fillIdentity(identities.single())
        val rows = identities.map { identity ->
            Row(identity.name, identity.fullName?.takeIf { it != identity.name }, listOfNotNull(identity.name, identity.fullName, identity.email).joinToString(" ")) { fillIdentity(identity) }
        }
        showList(rows, noMatch = false, search = R.string.autofill_search_identities, remember = 0, any = R.string.autofill_choose_identity, unknown = R.string.autofill_choose_identity, choose = R.string.autofill_choose_identity)
    }

    private fun showList(rows: List<Row>, noMatch: Boolean, search: Int, remember: Int, any: Int, unknown: Int, choose: Int) {
        findViewById<View>(R.id.autofill_picker).visibility = View.VISIBLE
        val message = findViewById<TextView>(R.id.autofill_message)
        val unchecked = claimed
        message.text = when {
            target == null && unchecked != null -> getString(R.string.autofill_unverified_page, unchecked)
            target == null -> getString(any)
            noMatch -> getString(unknown, targetLabel())
            else -> getString(choose, targetLabel())
        }
        message.visibility = View.VISIBLE
        val box = findViewById<CheckBox>(R.id.autofill_remember)
        if (remember != 0) box.setText(remember)
        box.visibility = if (remember != 0 && target != null && noMatch) View.VISIBLE else View.GONE
        val adapter = RowAdapter(this, rows)
        val list = findViewById<ListView>(R.id.autofill_list)
        list.adapter = adapter
        list.setOnItemClickListener { _, _, position, _ -> adapter.getItem(position).pick(box.isChecked) }
        findViewById<EditText>(R.id.autofill_search).apply {
            setHint(search)
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit

                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit

                override fun afterTextChanged(s: Editable?) = adapter.filter(s?.toString().orEmpty())
            })
        }
    }

    /** Remembers the pick of [id] in [vault] for the target, when asked; filling goes on if it can't. */
    private fun rememberPick(vault: String, id: String, remember: Boolean) {
        val target = target
        if (!remember || target == null) return
        try {
            store.remember(Pick(vault, target, id), login = forLogin)
        } catch (_: Exception) {
            // Filled all the same; the pick is offered again next time.
        }
    }

    private fun fillCode(chosen: CopyAccount, remember: Boolean) = confirmed {
        rememberPick(chosen.vault, chosen.id, remember)
        val code = Otp.code(chosen, System.currentTimeMillis() / 1000)
        val presentation = KemlockAutofillService.presentation(this, chosen.name, getString(R.string.autofill_app_name))
        @Suppress("DEPRECATION")
        val dataset = Dataset.Builder(presentation)
        fieldIds.forEachIndexed { i, id ->
            val character = characters.getOrElse(i) { -1 }
            val value = if (character < 0) code else code.getOrNull(character)?.toString() ?: ""
            @Suppress("DEPRECATION")
            dataset.setValue(id, AutofillValue.forText(value), presentation)
        }
        finishWith(dataset.build())
    }

    /** Fills the username and the password the form has fields for; a login missing both leaves the form as it was. */
    private fun fillLogin(chosen: LoginEntry, remember: Boolean) = confirmed {
        rememberPick(chosen.vault, chosen.id, remember)
        val values = listOfNotNull(
            usernameId?.let { id -> chosen.username?.let { id to it } },
            passwordId?.let { id -> chosen.password?.let { id to it } },
        )
        if (values.isEmpty()) return@confirmed finish()
        val presentation = KemlockAutofillService.presentation(this, chosen.username ?: chosen.name, getString(R.string.autofill_app_name))
        @Suppress("DEPRECATION")
        val dataset = Dataset.Builder(presentation)
        for ((id, text) in values) {
            @Suppress("DEPRECATION")
            dataset.setValue(id, AutofillValue.forText(text), presentation)
        }
        copyLinkedCode(chosen) { finishWith(dataset.build()) }
    }

    /** Fills the fields the form has for [card]: the expiry as the form asks, a month or year as a list or as digits. */
    private fun fillCard(card: CardEntry) = confirmed {
        fillForm(card.name.ifEmpty { card.masked }, formFields.mapNotNull { f -> FormValues.card(card, f)?.let { f.id to it } })
    }

    private fun fillIdentity(identity: IdentityEntry) = confirmed {
        fillForm(identity.name, formFields.mapNotNull { f -> FormValues.identity(identity, f)?.let { f.id to it } })
    }

    private fun fillForm(title: String, values: List<Pair<AutofillId, FormValue>>) {
        if (values.isEmpty()) return finish()
        val presentation = KemlockAutofillService.presentation(this, title, getString(R.string.autofill_app_name))
        @Suppress("DEPRECATION")
        val dataset = Dataset.Builder(presentation)
        for ((id, value) in values) {
            val autofill = when (value) {
                is FormValue.Text -> AutofillValue.forText(value.text)
                is FormValue.Option -> AutofillValue.forList(value.index)
            }
            @Suppress("DEPRECATION")
            dataset.setValue(id, autofill, presentation)
        }
        finishWith(dataset.build())
    }

    /**
     * Copies the code linked to a filled login when its vault copies codes (the Copy code setting),
     * marked sensitive, and clears it after the vault's delay; then runs [then]. The copy waits for
     * the window to have focus, which Android asks of a copy, and goes ahead without it after a moment.
     */
    private fun copyLinkedCode(login: LoginEntry, then: () -> Unit) {
        val totp = login.totp
        val takes = store.takes(login.vault)
        if (totp == null || takes?.copyCode == false) return then()
        val copy = Runnable {
            if (LinkedCode.copy(this, login, takes)) Toast.makeText(applicationContext, R.string.autofill_code_copied, Toast.LENGTH_SHORT).show()
            then()
        }
        if (hasWindowFocus()) return copy.run()
        pendingFocus = copy
        window.decorView.postDelayed({ pendingFocus?.let { pendingFocus = null; it.run() } }, FOCUS_WAIT_MS)
    }

    /** Runs [fill] now, or once the person has read the warnings about the site and gone on. */
    private fun confirmed(fill: () -> Unit) {
        if (warnings.isEmpty() || warned) return fill()
        showWarnings(this, site?.host.orEmpty(), warnings) {
            warned = true
            fill()
        }
    }

    private fun finishWith(dataset: Dataset) {
        setResult(Activity.RESULT_OK, Intent().putExtra(AutofillManager.EXTRA_AUTHENTICATION_RESULT, dataset))
        finish()
    }

    /** Biometrics changed since the key was made: nothing written before opens, so it all goes. */
    private fun invalidated() {
        store.removeAll()
        showMessage(getString(reopenText()))
    }

    private fun showMessage(text: String) {
        findViewById<View>(R.id.autofill_picker).visibility = View.GONE
        findViewById<TextView>(R.id.autofill_message).apply {
            this.text = text
            visibility = View.VISIBLE
        }
        findViewById<Button>(R.id.autofill_cancel).setText(R.string.autofill_close)
    }

    /** A website's host, or an app's name with its package, since any app can call itself github.com. */
    private fun targetLabel(): String = when (val t = target) {
        is Target.Web -> t.host
        is Target.App -> {
            val name = try {
                packageManager.getApplicationLabel(packageManager.getApplicationInfo(t.packageName, 0)).toString()
            } catch (_: Exception) {
                null
            }
            if (name.isNullOrBlank() || name == t.packageName) t.packageName else getString(R.string.autofill_app_label, name, t.packageName)
        }
        null -> site?.host ?: claimed?.let { getString(R.string.autofill_unverified_label, it) } ?: getString(R.string.autofill_this_app)
    }

    private fun promptTitle() = when (mode) {
        Mode.LOGIN -> R.string.autofill_prompt_login_title
        Mode.CARD -> R.string.autofill_prompt_card_title
        Mode.IDENTITY -> R.string.autofill_prompt_identity_title
        Mode.CODE -> R.string.autofill_prompt_title
    }

    private fun failedText() = when (mode) {
        Mode.LOGIN -> R.string.autofill_failed_logins
        Mode.CARD, Mode.IDENTITY -> R.string.autofill_failed_forms
        Mode.CODE -> R.string.autofill_failed
    }

    private fun reopenText() = when (mode) {
        Mode.LOGIN -> R.string.autofill_reopen_logins
        Mode.CARD, Mode.IDENTITY -> R.string.autofill_reopen_forms
        Mode.CODE -> R.string.autofill_reopen
    }

    private enum class Mode { CODE, LOGIN, CARD, IDENTITY }

    /** One row of the list: an account or a login, the words search looks in, and what picking it does. */
    private class Row(val title: String, val subtitle: String?, words: String, val pick: (remember: Boolean) -> Unit) {
        val words = words.lowercase()
    }

    private class RowAdapter(context: Context, private val all: List<Row>) : BaseAdapter() {
        private val inflater = LayoutInflater.from(context)
        private var shown = all

        fun filter(query: String) {
            val q = query.trim().lowercase()
            shown = if (q.isEmpty()) all else all.filter { it.words.contains(q) }
            notifyDataSetChanged()
        }

        override fun getCount() = shown.size

        override fun getItem(position: Int) = shown[position]

        override fun getItemId(position: Int) = position.toLong()

        override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
            val view = convertView ?: inflater.inflate(R.layout.autofill_account_row, parent, false)
            val item = shown[position]
            view.findViewById<TextView>(R.id.autofill_row_title).text = item.title
            view.findViewById<TextView>(R.id.autofill_row_subtitle).apply {
                text = item.subtitle.orEmpty()
                visibility = if (item.subtitle.isNullOrEmpty()) View.GONE else View.VISIBLE
            }
            return view
        }
    }

    companion object {
        private const val EXTRA_MODE = "com.arsslensoft.klavidor.autofill.MODE"
        private const val EXTRA_IDS = "com.arsslensoft.klavidor.autofill.IDS"
        private const val EXTRA_CHARACTERS = "com.arsslensoft.klavidor.autofill.CHARACTERS"
        private const val EXTRA_USERNAME = "com.arsslensoft.klavidor.autofill.USERNAME"
        private const val EXTRA_PASSWORD = "com.arsslensoft.klavidor.autofill.PASSWORD"
        private const val EXTRA_TARGET = "com.arsslensoft.klavidor.autofill.TARGET"
        private const val EXTRA_VAULT = "com.arsslensoft.klavidor.autofill.VAULT"
        private const val EXTRA_ACCOUNT = "com.arsslensoft.klavidor.autofill.ACCOUNT"
        private const val EXTRA_HOST = "com.arsslensoft.klavidor.autofill.HOST"
        private const val EXTRA_NOTICE = "com.arsslensoft.klavidor.autofill.NOTICE"
        private const val EXTRA_LINKED = "com.arsslensoft.klavidor.autofill.LINKED"
        private const val EXTRA_CLAIMED = "com.arsslensoft.klavidor.autofill.CLAIMED"
        private const val EXTRA_ANOTHER = "com.arsslensoft.klavidor.autofill.ANOTHER"
        private const val EXTRA_FORM = "com.arsslensoft.klavidor.autofill.FORM"
        private const val MODE_LOGIN = "login"
        private const val MODE_CARD = "card"
        private const val MODE_IDENTITY = "identity"
        private const val FOCUS_WAIT_MS = 1500L

        /**
         * Shows [warnings] about [host] on a screen backed by `R.layout.autofill_unlock`
         * ([AutofillUnlockActivity] and `PasswordGetActivity`), and runs [onContinue] if the
         * person chooses to go on.
         */
        fun showWarnings(activity: Activity, host: String, warnings: List<HostWarning>, onContinue: () -> Unit) {
            activity.findViewById<View>(R.id.autofill_picker).visibility = View.GONE
            val unicode = PhishingGuard.unicodeHost(host)
            val shown = if (unicode == host) host else "$unicode ($host)"
            val lines = warnings.map { warning ->
                when (warning.kind) {
                    WarningKind.MIXED_SCRIPT -> activity.getString(R.string.autofill_warn_mixed_script)
                    WarningKind.CONFUSABLE_SCRIPT -> activity.getString(R.string.autofill_warn_confusable)
                    WarningKind.LOOKALIKE -> activity.getString(R.string.autofill_warn_lookalike, warning.detail.orEmpty())
                    WarningKind.UNDECODABLE -> activity.getString(R.string.autofill_warn_undecodable)
                    WarningKind.BREACHED -> activity.getString(R.string.autofill_warn_breached)
                    WarningKind.INSECURE -> activity.getString(R.string.autofill_warn_insecure)
                    WarningKind.UNVERIFIED_SCHEME -> activity.getString(R.string.autofill_warn_unverified)
                }
            }
            activity.findViewById<TextView>(R.id.autofill_message).apply {
                text = (listOf(activity.getString(R.string.autofill_warn_title), activity.getString(R.string.autofill_warn_intro, shown)) + lines.map { "• $it" }).joinToString("\n\n")
                visibility = View.VISIBLE
            }
            activity.findViewById<Button>(R.id.autofill_continue).apply {
                visibility = View.VISIBLE
                setOnClickListener {
                    visibility = View.GONE
                    onContinue()
                }
            }
        }

        private fun Intent.withSite(site: SiteCheck.Site?, linked: Set<String>, claimed: String?): Intent = this
            .putExtra(EXTRA_CLAIMED, claimed)
            .putExtra(EXTRA_HOST, site?.host)
            .putExtra(EXTRA_NOTICE, site?.notice?.name)
            .putExtra(EXTRA_LINKED, linked.toTypedArray())

        fun intent(
            context: Context,
            fields: List<CodeField<AutofillId>>,
            target: Target?,
            vault: String?,
            account: String?,
            site: SiteCheck.Site? = null,
            linked: Set<String> = emptySet(),
            claimed: String? = null,
            another: Boolean = false,
        ): Intent =
            Intent(context, AutofillUnlockActivity::class.java)
                .putParcelableArrayListExtra(EXTRA_IDS, ArrayList(fields.map { it.id }))
                .putExtra(EXTRA_CHARACTERS, fields.map { it.character ?: -1 }.toIntArray())
                .putExtra(EXTRA_TARGET, target?.toString())
                .putExtra(EXTRA_VAULT, vault)
                .putExtra(EXTRA_ACCOUNT, account)
                .withSite(site, linked, claimed)
                .putExtra(EXTRA_ANOTHER, another)

        /** Fills [login] of [vault] into the form's [username] and [password] fields; with no login, the list. */
        fun loginIntent(
            context: Context,
            username: AutofillId?,
            password: AutofillId?,
            target: Target?,
            vault: String?,
            login: String?,
            site: SiteCheck.Site? = null,
            linked: Set<String> = emptySet(),
            claimed: String? = null,
            another: Boolean = false,
        ): Intent =
            Intent(context, AutofillUnlockActivity::class.java)
                .putExtra(EXTRA_MODE, MODE_LOGIN)
                .putExtra(EXTRA_USERNAME, username)
                .putExtra(EXTRA_PASSWORD, password)
                .putExtra(EXTRA_TARGET, target?.toString())
                .putExtra(EXTRA_VAULT, vault)
                .putExtra(EXTRA_ACCOUNT, login)
                .withSite(site, linked, claimed)
                .putExtra(EXTRA_ANOTHER, another)

        /** Fills the card or identity [id] of [vault] into [fields] of a payment or contact form; with none, the list. */
        fun formIntent(context: Context, group: FormGroup, fields: List<FormField<AutofillId>>, target: Target?, site: SiteCheck.Site?, vault: String?, id: String?, claimed: String? = null): Intent =
            Intent(context, AutofillUnlockActivity::class.java)
                .putExtra(EXTRA_MODE, if (group == FormGroup.CARD) MODE_CARD else MODE_IDENTITY)
                .putExtra(EXTRA_FORM, FormFieldBundle.pack(fields))
                .putExtra(EXTRA_TARGET, target?.toString())
                .putExtra(EXTRA_VAULT, vault)
                .putExtra(EXTRA_ACCOUNT, id)
                .withSite(site, emptySet(), claimed)
    }
}

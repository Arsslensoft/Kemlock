package com.arsslensoft.klavidor.autofill

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.app.assist.AssistStructure
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.graphics.BlendMode
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.service.autofill.AutofillService
import android.service.autofill.BatchUpdates
import android.service.autofill.CharSequenceTransformation
import android.service.autofill.CustomDescription
import android.service.autofill.Dataset
import android.service.autofill.FillCallback
import android.service.autofill.FillRequest
import android.service.autofill.FillResponse
import android.service.autofill.InlinePresentation
import android.service.autofill.RegexValidator
import android.service.autofill.SaveCallback
import android.service.autofill.SaveInfo
import android.service.autofill.SaveRequest
import android.view.View
import android.view.autofill.AutofillId
import android.widget.RemoteViews
import androidx.annotation.RequiresApi
import androidx.autofill.inline.UiVersions
import androidx.autofill.inline.v1.InlineSuggestionUi
import com.arsslensoft.klavidor.R
import com.arsslensoft.klavidor.passkeys.BundledBrowsers
import com.arsslensoft.klavidor.passkeys.Caller
import com.arsslensoft.klavidor.passkeys.PasskeyStore
import com.arsslensoft.klavidor.passkeys.TrustedBrowsers
import com.arsslensoft.klavidor.passwords.GeneratedPasswords
import com.arsslensoft.klavidor.passwords.PasswordSuggestActivity
import com.arsslensoft.klavidor.passwords.SaveDecision
import com.arsslensoft.klavidor.passwords.SaveFields
import com.arsslensoft.klavidor.passwords.SavingVaults
import com.arsslensoft.klavidor.passwords.SiteRules
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.regex.Pattern
import kotlin.random.Random

/**
 * Klavidor's autofill service (openspec: add-passwords, the code-autofill and password-autofill
 * specs): on a one-time code field of another app or website, or any field the person asks to
 * autofill from its menu, it suggests the matching accounts, by name when the vault keeps an
 * index, and one "Fill a code" suggestion; on a login form's username or password, the matching
 * logins by name and one "Another login". A website counts only in a browser on the list of
 * trusted browsers, and only over https ([Matching.target]): a page of anything else gets no
 * code or login by name, no remembered pick and no offer to save. Every suggestion opens
 * [AutofillUnlockActivity], which asks for biometrics before any code or password is filled.
 *
 * On a payment form it suggests the vault's cards by name, and on a contact or address form its
 * identities, with one "Another card" or "Another identity"; the form's expiry, birthday and
 * country are filled as the form asks for them ([FormFinder], [FormValues]). A form sent with a card
 * or identity of its own is offered for saving into the vault ([FormSave]). An app matches the
 * logins of the sites whose Digital Asset Links name it ([AppLinks]), and a request in
 * compatibility mode (browsers that don't say the page's address or scheme) is taken for a website
 * only in a trusted browser, with a warning that the scheme is unknown. The fill screen warns
 * about a lookalike, mixed-alphabet, breached or http site before filling ([PhishingGuard]).
 */
@RequiresApi(Build.VERSION_CODES.O)
class KemlockAutofillService : AutofillService() {
    override fun onFillRequest(request: FillRequest, cancellationSignal: CancellationSignal, callback: FillCallback) {
        // Off the main thread: an app's asset links may be asked of the network, for a moment
        val job = worker.submit {
            val response = try {
                respond(request)
            } catch (_: InterruptedException) {
                // Cancelled (or the service going away): the system no longer waits for an answer
                Thread.currentThread().interrupt()
                return@submit
            } catch (_: Exception) {
                null
            }
            if (!Thread.currentThread().isInterrupted) callback.onSuccess(response)
        }
        cancellationSignal.setOnCancelListener { job.cancel(true) }
    }

    /**
     * Keeps the login a sent form holds (openspec: add-passwords, the password-autofill spec), in
     * the vault the prompt named: sealed to its inbox key, for the app to take in when the vault is
     * next opened. It opens nothing, so it needs no biometrics; a login saved in an app is picked
     * for it there, so it is suggested by name next time.
     */
    override fun onSaveRequest(request: SaveRequest, callback: SaveCallback) {
        try {
            save(request)
        } catch (_: Exception) {
            // Nothing to keep, or the inbox can't be written: the prompt goes, and the form is as it was
        }
        callback.onSuccess()
    }

    private fun save(request: SaveRequest) {
        val state = request.clientState ?: return
        state.getString(STATE_FORM)?.let { return saveForm(request, state, it) }
        val target = state.getString(STATE_TARGET)?.let(Target::parse) ?: return
        val vault = state.getString(STATE_VAULT) ?: return
        @Suppress("DEPRECATION")
        val fields = SaveFields<AutofillId>(
            state.getParcelable(STATE_USERNAME),
            state.getParcelable(STATE_PASSWORD),
            state.getParcelableArrayList<AutofillId>(STATE_NEW_PASSWORDS).orEmpty(),
        )
        // Every screen of the form, oldest first, so the values typed last count
        val roots = request.fillContexts.flatMap { context ->
            (0 until context.structure.windowNodeCount).map { ViewNodeField(context.structure.getWindowNodeAt(it).rootViewNode, context.structure.activityComponent.packageName) }
        }
        val store = AutofillStore(this)
        val (_, picks) = store.suggestions()
        val result = SaveDecision.decide(
            roots,
            fields,
            target,
            vault,
            store.indexLogins(),
            picks,
            appLabel(this, target),
            System.currentTimeMillis(),
            { GeneratedPasswords.wasGenerated(this, it) },
            { UUID.randomUUID().toString() },
            state.getStringArray(STATE_LINKED)?.toSet().orEmpty(),
        ) ?: return
        PasskeyStore(this).saveLogin(vault, result.record)
        if (target is Target.App && !result.update) {
            try {
                store.remember(Pick(vault, target, result.record.id), login = true)
            } catch (_: Exception) {
                // Saved all the same; the person picks it in the app once
            }
        }
    }

    private fun respond(request: FillRequest): FillResponse? {
        val structure = request.fillContexts.lastOrNull()?.structure ?: return null
        val packageName = structure.activityComponent.packageName
        if (packageName == this.packageName) return null
        val store = AutofillStore(this)
        // A vault whose copy holds passkeys alone has neither a code nor a login to offer
        val codes = store.fillsCodes()
        // Cards and identities: to fill, or to save from a form that is sent
        val forms = store.fillsCards() || store.fillsIdentities() || SavingVaults.forms(this).isNotEmpty()
        // Asked for from a field's menu: that field is filled even when nothing says it wants a code
        val manual = request.flags and FillRequest.FLAG_MANUAL_REQUEST != 0
        // Without a login to fill there is still one to save; but asked for by hand, a code is what can be filled
        val logins = store.fillsLogins() || (store.readsLoginForms() && !(manual && codes))
        if (!codes && !logins && !forms) return null
        val roots = (0 until structure.windowNodeCount).map { ViewNodeField(structure.getWindowNodeAt(it).rootViewNode, packageName) }
        val compat = request.flags and COMPAT_FLAG != 0
        val login = if (logins) FieldFinder.findLogin(roots, compat) else null
        val found = if (codes) FieldFinder.find(roots, manual, compat) else FoundFields(emptyList(), null)
        fun offered(group: FormGroup) = if (forms) FormFinder.find(roots, group, compat).takeIf { !it.isEmpty && (manual || it.worthOffering(group)) } else null
        val cardForm = offered(FormGroup.CARD)
        val identityForm = offered(FormGroup.IDENTITY)
        // The field the person is in decides (a card or contact field before a login or a code); a "login" with
        // an email and no password on a contact form is no login; with none in focus, a code field before a login form
        when (FillChoice.choose(login, found, cardForm, identityForm)) {
            Fill.LOGIN -> return loginResponse(request, store, login!!, packageName, compat, isBrowser(this, packageName) || Matching.onPage(roots, login.all))
            Fill.FORM -> {
                val ids = (cardForm?.ids.orEmpty() + identityForm?.ids.orEmpty())
                return formResponse(request, store, cardForm, identityForm, packageName, compat, isBrowser(this, packageName) || Matching.onPage(roots, ids))
            }
            Fill.CODE -> Unit
            null -> return null
        }

        // A website only from a trusted browser; any other app is matched as itself, whatever site it names
        val caller = signers(this, packageName)
        val browsers = BundledBrowsers.get(this)
        val page = isBrowser(this, packageName) || Matching.onPage(roots, found.fields.map { it.id })
        val target = Matching.target(found.webDomain, found.webScheme, caller, browsers, compat, page)
        val site = SiteCheck.of(found.webDomain, found.webScheme, caller, browsers)
        val claimed = claimedSite(found.webDomain, caller, browsers)
        val (index, picks) = store.suggestions()
        val linked = linkedHosts(target, packageName, index.flatMap { it.domains })
        val matches = Matching.matching(target, index, picks, { it.vault }, { it.id }, { it.domains }, linked)

        // The keyboard's strip holds so many suggestions; one is kept for picking any account.
        val limit = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) inlineLimit(request) else MAX_SUGGESTIONS + 1
        val response = FillResponse.Builder()
        val shown = matches.take(minOf(MAX_SUGGESTIONS, limit - 1).coerceAtLeast(0))
        shown.forEachIndexed { i, account -> response.addDataset(dataset(request, found, target, site, claimed, linked, account, i)) }
        // Always one more, to pick any account once biometrics pass.
        response.addDataset(dataset(request, found, target, site, claimed, linked, null, shown.size, another = shown.isNotEmpty()))
        return response.build()
    }

    /**
     * A login form's suggestions: each login that matches the site or app, by name, and one more
     * for any login once biometrics pass; on a sign-up or change-password form, with suggesting
     * on, "Suggest a strong password" too, first when the new password is the focused field. A
     * sign-up form, with no current password to fill, gets no login, and nor does any form while no
     * vault holds one: what is typed into it is offered for saving alone.
     */
    private fun loginResponse(request: FillRequest, store: AutofillStore, login: LoginFields<AutofillId>, packageName: String, compat: Boolean, page: Boolean): FillResponse? {
        val signsIn = store.fillsLogins() && (login.password != null || (login.username != null && !login.asksNewPassword))
        val suggests = login.asksNewPassword && store.vaults().any(store::suggestsPasswords)
        // As for codes: a site not loaded over https is no target, so no login by name, no pick and no save
        val caller = signers(this, packageName)
        val browsers = BundledBrowsers.get(this)
        val target = Matching.target(login.webDomain, login.webScheme, caller, browsers, compat, page)
        val site = SiteCheck.of(login.webDomain, login.webScheme, caller, browsers)
        val claimed = claimedSite(login.webDomain, caller, browsers)
        // The vault a sent form's login goes into, while one saves logins: the one opened last
        val saving = if (target != null && (login.password != null || login.asksNewPassword)) SavingVaults.ordered(this).firstOrNull() else null
        if (!signsIn && !suggests && saving == null) return null
        val limit = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) inlineLimit(request) else MAX_SUGGESTIONS + 1
        val response = FillResponse.Builder()
        var position = 0
        val suggestFirst = suggests && (login.focused == LoginRole.NEW_PASSWORD || !signsIn)
        if (suggestFirst) response.addDataset(suggestDataset(request, login, target, position++))
        // The logins of the sites linked to the app: what it fills, and what a sent form updates
        val linked = if (signsIn || saving != null) linkedHosts(target, packageName, store.indexLogins().flatMap { it.domains }) else emptySet()
        if (signsIn) {
            val (_, picks) = store.suggestions()
            val indexed = store.indexLogins()
            val matches = Matching.matching(target, indexed, picks, { it.vault }, { it.id }, { it.domains }, linked)
            val room = limit - position - 1 - (if (suggests && !suggestFirst) 1 else 0)
            val shown = matches.take(minOf(MAX_SUGGESTIONS, room).coerceAtLeast(0))
            shown.forEach { entry -> response.addDataset(loginDataset(request, login, target, site, claimed, linked, entry, position++)) }
            // Always one more, to pick any login once biometrics pass.
            response.addDataset(loginDataset(request, login, target, site, claimed, linked, null, position++, another = shown.isNotEmpty()))
        }
        if (suggests && !suggestFirst) response.addDataset(suggestDataset(request, login, target, position))
        // A save prompt Android refuses costs saving only, never the suggestions beside it
        val prompt = if (saving != null && target != null) optionalPart { saveInfo(login, target, saving, store, linked) } else null
        if (prompt != null) {
            response.setSaveInfo(prompt)
            response.setClientState(
                Bundle().apply {
                    putString(STATE_TARGET, target.toString())
                    putStringArray(STATE_LINKED, linked.toTypedArray())
                    putString(STATE_VAULT, saving)
                    putParcelable(STATE_USERNAME, login.username)
                    putParcelable(STATE_PASSWORD, login.password)
                    putParcelableArrayList(STATE_NEW_PASSWORDS, ArrayList(login.newPasswords))
                },
            )
        }
        return if (!signsIn && !suggests && prompt == null) null else response.build()
    }

    /**
     * Asks Android to offer saving once the form is sent: the new password, else the current one,
     * required, the username and the rest optional, saved when the form's fields go away. The
     * prompt names the site or app, the username typed and the vault, and reads "Update in
     * Klavidor?" when the vault holds a login for that site and username.
     */
    private fun saveInfo(login: LoginFields<AutofillId>, target: Target, vault: String, store: AutofillStore, linked: Set<String>): SaveInfo {
        val required = login.newPasswords.firstOrNull() ?: login.password!!
        val optional = (listOfNotNull(login.username, login.password) + login.newPasswords).filter { it != required }
        val type = SaveInfo.SAVE_DATA_TYPE_PASSWORD or (if (login.username != null) SaveInfo.SAVE_DATA_TYPE_USERNAME else 0)
        val where = (target as? Target.Web)?.host ?: appLabel(this, target)
        val vaultName = SavingVaults.name(this, vault)
        val builder = SaveInfo.Builder(type, arrayOf(required))
            .setFlags(SaveInfo.FLAG_SAVE_ON_ALL_VIEWS_INVISIBLE)
        if (optional.isNotEmpty()) builder.setOptionalIds(optional.toTypedArray())
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val (_, picks) = store.suggestions()
            val known = SaveDecision.knownUsernames(target, vault, store.indexLogins(), picks, linked)
            builder.setCustomDescription(saveDescription(login.username, where, vaultName, known))
        } else {
            // Android takes one description or the other: with both, build() throws
            builder.setDescription(getString(R.string.password_save_description, where, vaultName))
        }
        return builder.build()
    }

    @RequiresApi(Build.VERSION_CODES.P)
    private fun saveDescription(username: AutofillId?, where: String, vaultName: String, known: List<String>): CustomDescription {
        fun views(title: Int) = RemoteViews(packageName, R.layout.autofill_save).apply {
            setTextViewText(R.id.autofill_save_title, getString(title))
            setTextViewText(R.id.autofill_save_site, where)
            setTextViewText(R.id.autofill_save_vault, getString(R.string.password_save_vault, vaultName))
        }
        val builder = CustomDescription.Builder(views(R.string.password_save_title))
        if (username != null) {
            // The username as typed, whatever it is
            builder.addChild(R.id.autofill_save_username, CharSequenceTransformation.Builder(username, Pattern.compile("^(.*)$"), "$1").build())
            if (known.isNotEmpty()) {
                // A username the vault holds a login for, whatever its case: the password is an update
                val pattern = Pattern.compile("^\\s*(?:" + known.joinToString("|") { Pattern.quote(it) } + ")\\s*$", Pattern.CASE_INSENSITIVE)
                val update = RemoteViews(packageName, R.layout.autofill_save).apply { setTextViewText(R.id.autofill_save_title, getString(R.string.password_update_title)) }
                builder.batchUpdate(RegexValidator(username, pattern), BatchUpdates.Builder().updateTemplate(update).build())
            }
        }
        return builder.build()
    }

    /**
     * "Suggest a strong password": opens [PasswordSuggestActivity], with no biometrics, to fill a
     * password made for the site's rules into the new password and its confirmation.
     */
    private fun suggestDataset(request: FillRequest, login: LoginFields<AutofillId>, target: Target?, position: Int): Dataset {
        val title = getString(R.string.password_suggest)
        val presentation = presentation(this, title, getString(R.string.autofill_app_name))
        val site = (target as? Target.Web)?.host
        val rules = login.newPasswordRules ?: site?.let { SiteRules.bundled(this).textFor(it) }
        val vault = SavingVaults.ordered(this).firstOrNull()
        val sheet = PasswordSuggestActivity.intent(
            this,
            login.newPasswords,
            site,
            label = site ?: appLabel(this, target),
            rules = rules,
            maxLength = login.newPasswordMaxLength,
            vault = vault,
            vaultName = vault?.let { SavingVaults.name(this, it) },
        )
        val sender = PendingIntent.getActivity(this, nextRequestCode(), sheet, PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_MUTABLE).intentSender
        @Suppress("DEPRECATION")
        val builder = Dataset.Builder(presentation)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            inlinePresentation(request, title, position)?.let {
                @Suppress("DEPRECATION")
                builder.setInlinePresentation(it)
            }
        }
        for (id in login.newPasswords) {
            @Suppress("DEPRECATION")
            builder.setValue(id, null, presentation)
        }
        builder.setAuthentication(sender)
        return builder.build()
    }

    private fun loginDataset(
        request: FillRequest,
        login: LoginFields<AutofillId>,
        target: Target?,
        site: SiteCheck.Site?,
        claimed: String?,
        linked: Set<String>,
        entry: LoginEntry?,
        position: Int,
        another: Boolean = false,
    ): Dataset {
        // Named by its username with the login's name: "ada@example.org", "Larkspur Mail"
        val title = entry?.let { it.username ?: it.name } ?: getString(R.string.autofill_another_login)
        val subtitle = entry?.takeIf { it.username != null }?.name ?: getString(R.string.autofill_app_name)
        val presentation = presentation(this, title, subtitle)
        val unlock = AutofillUnlockActivity.loginIntent(this, login.username, login.password, target, entry?.vault, entry?.id, site, linked, claimed, another)
        val sender = PendingIntent.getActivity(this, nextRequestCode(), unlock, PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_MUTABLE).intentSender
        @Suppress("DEPRECATION")
        val builder = Dataset.Builder(presentation)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            inlinePresentation(request, title, position, subtitle)?.let {
                @Suppress("DEPRECATION")
                builder.setInlinePresentation(it)
            }
        }
        for (id in listOfNotNull(login.username, login.password)) {
            @Suppress("DEPRECATION")
            builder.setValue(id, null, presentation)
        }
        builder.setAuthentication(sender)
        return builder.build()
    }

    /**
     * The hosts of [domains] (the vault's logins' sites) whose Digital Asset Links name this app,
     * for an app that isn't a browser, from the answers kept ([AppLinks.cached]): a fill request
     * never waits for the network, so the time it takes says nothing of which sites the vault
     * holds. Sites not asked about lately are asked in the background, for the next request. None
     * for a website, or when nothing in the vault looks like the app's.
     */
    private fun linkedHosts(target: Target?, packageName: String, domains: Collection<String>): Set<String> {
        if (target !is Target.App) return emptySet()
        val hosts = AppLinks.candidates(packageName, domains)
        if (hosts.isEmpty()) return emptySet()
        val app = signers(this, packageName) ?: return emptySet()
        return try {
            val appLinks = AppLinks.forContext(this)
            appLinks.warm(app, hosts)
            appLinks.cached(app, hosts)
        } catch (_: Exception) {
            emptySet()
        }
    }

    /**
     * A payment or contact form's suggestions: each card of the vault by name, "Another card", the
     * same for identities, and, when a vault saves forms, the offer to save the card or identity
     * once the form is sent. A card or identity is never matched to a site: the person picks it.
     */
    private fun formResponse(request: FillRequest, store: AutofillStore, cardForm: FoundForm<AutofillId>?, identityForm: FoundForm<AutofillId>?, packageName: String, compat: Boolean, page: Boolean): FillResponse? {
        if (cardForm == null && identityForm == null) return null
        val caller = signers(this, packageName)
        val browsers = BundledBrowsers.get(this)
        val first = cardForm ?: identityForm!!
        val target = Matching.target(first.webDomain, first.webScheme, caller, browsers, compat, page)
        val site = SiteCheck.of(first.webDomain, first.webScheme, caller, browsers)
        val claimed = claimedSite(first.webDomain, caller, browsers)
        val cards = if (cardForm != null) store.indexCards() else emptyList()
        val identities = if (identityForm != null) store.indexIdentities() else emptyList()
        val groups = listOf(cards.isNotEmpty(), identities.isNotEmpty()).count { it }
        val limit = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) inlineLimit(request) else MAX_SUGGESTIONS + 1
        val room = if (groups == 0) 0 else (limit / groups - 1).coerceIn(0, MAX_SUGGESTIONS)
        val response = FillResponse.Builder()
        var position = 0
        var datasets = 0
        if (cardForm != null && cards.isNotEmpty()) {
            for (card in cards.take(room)) {
                response.addDataset(formDataset(request, FormGroup.CARD, cardForm, target, site, claimed, card.name.ifEmpty { card.masked }, card.masked.takeIf { card.name.isNotEmpty() }, card.vault, card.id, position++))
                datasets++
            }
            response.addDataset(formDataset(request, FormGroup.CARD, cardForm, target, site, claimed, getString(R.string.autofill_another_card), null, null, null, position++))
            datasets++
        }
        if (identityForm != null && identities.isNotEmpty()) {
            for (identity in identities.take(room)) {
                response.addDataset(formDataset(request, FormGroup.IDENTITY, identityForm, target, site, claimed, identity.name, null, identity.vault, identity.id, position++))
                datasets++
            }
            response.addDataset(formDataset(request, FormGroup.IDENTITY, identityForm, target, site, claimed, getString(R.string.autofill_another_identity), null, null, null, position++))
            datasets++
        }
        // Saving a card or identity the form sends, in the vault opened last that saves them
        val vault = SavingVaults.forms(this).firstOrNull()
        var saves = false
        if (vault != null) {
            val saved = optionalPart { formSaveInfo(cardForm, identityForm, vault) }
            if (saved != null) {
                response.setSaveInfo(saved.first)
                response.setClientState(saved.second)
                saves = true
            }
        }
        return if (datasets == 0 && !saves) null else response.build()
    }

    private fun formDataset(
        request: FillRequest,
        group: FormGroup,
        form: FoundForm<AutofillId>,
        target: Target?,
        site: SiteCheck.Site?,
        claimed: String?,
        title: String,
        subtitle: String?,
        vault: String?,
        id: String?,
        position: Int,
    ): Dataset {
        val sub = subtitle ?: getString(R.string.autofill_app_name)
        val presentation = presentation(this, title, sub)
        val unlock = AutofillUnlockActivity.formIntent(this, group, form.fields, target, site, vault, id, claimed)
        val sender = PendingIntent.getActivity(this, nextRequestCode(), unlock, PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_MUTABLE).intentSender
        @Suppress("DEPRECATION")
        val builder = Dataset.Builder(presentation)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            inlinePresentation(request, title, position, sub)?.let {
                @Suppress("DEPRECATION")
                builder.setInlinePresentation(it)
            }
        }
        for (field in form.fields) {
            @Suppress("DEPRECATION")
            builder.setValue(field.id, null, presentation)
        }
        builder.setAuthentication(sender)
        return builder.build()
    }

    /**
     * Asks Android to offer saving the form once it is sent: a card when there is a card number
     * field, else an identity; the number (or one detail) required, the rest optional. The client
     * state carries the fields and the vault to [saveForm].
     */
    private fun formSaveInfo(card: FoundForm<AutofillId>?, identity: FoundForm<AutofillId>?, vault: String): Pair<SaveInfo, Bundle>? {
        val number = card?.fields?.firstOrNull { it.kind == FormKind.CARD_NUMBER }
        val group: String
        val fields: List<FormField<AutofillId>>
        val required: AutofillId
        val type: Int
        if (card != null && number != null) {
            group = FormInbox.CARD
            fields = card.fields
            required = number.id
            type = SaveInfo.SAVE_DATA_TYPE_CREDIT_CARD
        } else if (identity != null) {
            group = FormInbox.IDENTITY
            fields = identity.fields
            required = (identity.fields.firstOrNull { it.kind in IDENTITY_REQUIRED } ?: identity.fields.firstOrNull() ?: return null).id
            type = SaveInfo.SAVE_DATA_TYPE_ADDRESS
        } else {
            return null
        }
        val builder = SaveInfo.Builder(type, arrayOf(required))
            .setFlags(SaveInfo.FLAG_SAVE_ON_ALL_VIEWS_INVISIBLE)
            .setDescription(getString(R.string.autofill_form_save_description, SavingVaults.name(this, vault)))
        val optional = fields.map { it.id }.filter { it != required }
        if (optional.isNotEmpty()) builder.setOptionalIds(optional.toTypedArray())
        val state = Bundle().apply {
            putString(STATE_FORM, group)
            putString(STATE_VAULT, vault)
            putParcelableArrayList(STATE_FORM_IDS, ArrayList(fields.map { it.id }))
            putStringArray(STATE_FORM_KINDS, fields.map { it.kind.name }.toTypedArray())
        }
        return builder.build() to state
    }

    /** Keeps the card or identity a sent form holds, sealed to the vault's inbox key, for the app to take in. */
    private fun saveForm(request: SaveRequest, state: Bundle, group: String) {
        val vault = state.getString(STATE_VAULT) ?: return
        @Suppress("DEPRECATION")
        val ids = state.getParcelableArrayList<AutofillId>(STATE_FORM_IDS).orEmpty()
        val kinds = state.getStringArray(STATE_FORM_KINDS) ?: return
        val fields = ids.zip(kinds).mapNotNull { (id, name) -> FormKind.entries.firstOrNull { it.name == name }?.let { id to it } }
        val roots = request.fillContexts.flatMap { context ->
            (0 until context.structure.windowNodeCount).map { ViewNodeField(context.structure.getWindowNodeAt(it).rootViewNode, context.structure.activityComponent.packageName) }
        }
        val now = System.currentTimeMillis()
        val record = when (group) {
            FormInbox.CARD -> FormSave.card(roots, fields, UUID.randomUUID().toString(), { getString(R.string.autofill_card_saved_name, it) }, now)
            FormInbox.IDENTITY -> FormSave.identity(roots, fields, UUID.randomUUID().toString(), getString(R.string.autofill_identity_saved_name), now)
            else -> null
        } ?: return
        PasskeyStore(this).saveForm(vault, record)
    }

    @RequiresApi(Build.VERSION_CODES.R)
    private fun inlineLimit(request: FillRequest): Int = request.inlineSuggestionsRequest?.maxSuggestionCount?.coerceAtLeast(1) ?: (MAX_SUGGESTIONS + 1)

    private fun dataset(
        request: FillRequest,
        found: FoundFields<AutofillId>,
        target: Target?,
        site: SiteCheck.Site?,
        claimed: String?,
        linked: Set<String>,
        account: IndexAccount?,
        position: Int,
        another: Boolean = false,
    ): Dataset {
        val title = account?.issuer?.ifEmpty { null } ?: getString(R.string.autofill_fill_code)
        val presentation = presentation(this, title, getString(R.string.autofill_app_name))
        val unlock = AutofillUnlockActivity.intent(this, found.fields, target, account?.vault, account?.id, site, linked, claimed, another)
        val sender = PendingIntent.getActivity(this, nextRequestCode(), unlock, PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_MUTABLE).intentSender
        @Suppress("DEPRECATION")
        val builder = Dataset.Builder(presentation)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            inlinePresentation(request, title, position)?.let {
                @Suppress("DEPRECATION")
                builder.setInlinePresentation(it)
            }
        }
        for (field in found.fields) {
            @Suppress("DEPRECATION")
            builder.setValue(field.id, null, presentation)
        }
        builder.setAuthentication(sender)
        return builder.build()
    }

    /** The suggestion in the keyboard's strip, styled by the keyboard's spec for its [position]. */
    // getSlice() is how androidx.autofill's own docs and samples hand the content over; its lint is too strict.
    @SuppressLint("RestrictedApi")
    @RequiresApi(Build.VERSION_CODES.R)
    private fun inlinePresentation(request: FillRequest, title: String, position: Int, subtitle: String = getString(R.string.autofill_app_name)): InlinePresentation? {
        val specs = request.inlineSuggestionsRequest?.inlinePresentationSpecs
        if (specs.isNullOrEmpty()) return null
        val spec = specs[minOf(position, specs.size - 1)]
        if (!UiVersions.getVersions(spec.style).contains(UiVersions.INLINE_UI_VERSION_1)) return null
        val attribution = PendingIntent.getActivity(this, 0, Intent(), PendingIntent.FLAG_IMMUTABLE)
        // DST keeps the icon's own colours: a keyboard tints it otherwise, and a full-colour icon becomes a blot
        val icon = Icon.createWithResource(this, R.mipmap.ic_launcher).setTintBlendMode(BlendMode.DST)
        val slice = InlineSuggestionUi.newContentBuilder(attribution)
            .setTitle(title)
            .setSubtitle(subtitle)
            .setStartIcon(icon)
            .setContentDescription(getString(R.string.autofill_suggestion_description, title))
            .build()
            .slice
        return InlinePresentation(slice, spec, false)
    }

    private val worker: ExecutorService = Executors.newCachedThreadPool()

    override fun onDestroy() {
        worker.shutdownNow()
        super.onDestroy()
    }

    companion object {
        private const val MAX_SUGGESTIONS = 4

        // FillRequest.FLAG_COMPATIBILITY_MODE_REQUEST, whose constant newer SDKs expose than the lowest this app supports
        private const val COMPAT_FLAG = 0x2
        private const val STATE_FORM = "com.arsslensoft.klavidor.autofill.FORM"
        private const val STATE_FORM_IDS = "com.arsslensoft.klavidor.autofill.FORM_IDS"
        private const val STATE_FORM_KINDS = "com.arsslensoft.klavidor.autofill.FORM_KINDS"
        private val IDENTITY_REQUIRED = setOf(FormKind.NAME_FULL, FormKind.NAME_GIVEN, FormKind.EMAIL, FormKind.ADDRESS_LINE1, FormKind.ADDRESS_STREET)
        private const val STATE_TARGET = "com.arsslensoft.klavidor.autofill.TARGET"
        private const val STATE_LINKED = "com.arsslensoft.klavidor.autofill.LINKED_HOSTS"
        private const val STATE_VAULT = "com.arsslensoft.klavidor.autofill.VAULT"
        private const val STATE_USERNAME = "com.arsslensoft.klavidor.autofill.USERNAME"
        private const val STATE_PASSWORD = "com.arsslensoft.klavidor.autofill.PASSWORD"
        private const val STATE_NEW_PASSWORDS = "com.arsslensoft.klavidor.autofill.NEW_PASSWORDS"
        /** Starts anywhere, so a new process doesn't reuse the codes of intents an older one still has out. */
        private var requestCode = Random.nextInt(1 shl 30)

        @Synchronized
        private fun nextRequestCode(): Int = ++requestCode

        /** An app's name, else its package, for a sheet that says what it fills; "this app" when there is none. */
        fun appLabel(context: Context, target: Target?): String {
            val app = target as? Target.App ?: return context.getString(R.string.autofill_this_app)
            val pm = context.packageManager
            return try {
                pm.getApplicationLabel(pm.getApplicationInfo(app.packageName, 0)).toString().ifBlank { app.packageName }
            } catch (_: PackageManager.NameNotFoundException) {
                app.packageName
            }
        }

        fun presentation(context: Context, title: String, subtitle: String): RemoteViews =
            RemoteViews(context.packageName, R.layout.autofill_suggestion).apply {
                setTextViewText(R.id.autofill_title, title)
                setTextViewText(R.id.autofill_subtitle, subtitle)
            }

        /** The domain a page names in an app that isn't a trusted browser: shown as unchecked, and believed for nothing. */
        private fun claimedSite(webDomain: String?, caller: Caller?, browsers: TrustedBrowsers): String? =
            webDomain?.takeIf { it.isNotBlank() && (caller == null || !browsers.trusts(caller)) }

        /**
         * Whether [packageName] opens web addresses of any host: a browser, trusted or not. Its
         * pages may not say their domain or be HTML to autofill, and it is still no app to save a
         * login for.
         */
        @Suppress("DEPRECATION")
        fun isBrowser(context: Context, packageName: String): Boolean = try {
            val probe = Intent(Intent.ACTION_VIEW, Uri.parse("https://browser.invalid/")).addCategory(Intent.CATEGORY_BROWSABLE).setPackage(packageName)
            context.packageManager.queryIntentActivities(probe, PackageManager.MATCH_ALL).isNotEmpty()
        } catch (_: Exception) {
            false
        }

        /**
         * The SHA-256 of each certificate the app is signed with, as the passkey provider reads a
         * caller's, or null when they can't be read: its signers now and, with one signer, the
         * rotation lineage, the original first, so a pick survives a rotation.
         */
        fun signers(context: Context, packageName: String): Caller? = try {
            val pm = context.packageManager
            fun digest(signature: Signature) = MessageDigest.getInstance("SHA-256").digest(signature.toByteArray())
            val caller = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                pm.getPackageInfo(packageName, PackageManager.GET_SIGNING_CERTIFICATES).signingInfo?.let { info ->
                    val multiple = info.hasMultipleSigners()
                    val lineage = if (multiple) emptyList() else info.signingCertificateHistory.orEmpty().map(::digest)
                    Caller(packageName, info.apkContentsSigners.orEmpty().map(::digest), lineage, multiple, forWebsite = false, origin = null)
                }
            } else {
                @Suppress("DEPRECATION")
                val signers = pm.getPackageInfo(packageName, PackageManager.GET_SIGNATURES).signatures.orEmpty().map(::digest)
                Caller(packageName, signers, if (signers.size > 1) emptyList() else signers, signers.size > 1, forWebsite = false, origin = null)
            }
            caller?.takeIf { it.signers.isNotEmpty() }
        } catch (_: PackageManager.NameNotFoundException) {
            null
        }
    }
}

/** A view of the structure being filled, as [FieldFinder] reads it. */
@RequiresApi(Build.VERSION_CODES.O)
private class ViewNodeField(private val node: AssistStructure.ViewNode, private val app: String) : FieldNode<AutofillId> {
    override val id: AutofillId? get() = node.autofillId
    override val autofillHints: List<String> get() = node.autofillHints?.toList().orEmpty()
    override val htmlTag: String? get() = node.htmlInfo?.tag
    override val htmlAttributes: Map<String, String>
        get() = node.htmlInfo?.attributes?.associate { (it.first ?: "").lowercase() to (it.second ?: "") }.orEmpty()
    override val idEntry: String? get() = node.idEntry
    override val hint: String? get() = node.hint
    override val contentDescription: String? get() = node.contentDescription?.toString()
    override val inputType: Int get() = node.inputType
    override val maxLength: Int get() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) node.maxTextLength else -1
    override val visible: Boolean get() = node.visibility == View.VISIBLE
    override val isText: Boolean get() = node.autofillType == View.AUTOFILL_TYPE_TEXT
    override val focused: Boolean get() = node.isFocused
    override val webDomain: String? get() = node.webDomain
    override val webScheme: String? get() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) node.webScheme else null
    override val children: List<FieldNode<AutofillId>> get() = (0 until node.childCount).map { ViewNodeField(node.getChildAt(it), app) }
    override val ownView: Boolean get() = node.idPackage == app
    override val isWebContent: Boolean get() = node.className == "android.webkit.WebView"
    override val value: String?
        get() = node.autofillValue?.let { v ->
            when {
                v.isText -> v.textValue.toString()
                // A list field (a month, a country): the option picked, as the form words it
                v.isList -> node.autofillOptions?.getOrNull(v.listValue)?.toString()
                else -> null
            }
        }
    override val autofillOptions: List<String> get() = node.autofillOptions?.map { it.toString() }.orEmpty()
    override val isList: Boolean get() = node.autofillType == View.AUTOFILL_TYPE_LIST
}

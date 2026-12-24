package com.arsslensoft.klavidor.autofill

import java.util.logging.Logger

/** What a fill request is answered with. */
enum class Fill { LOGIN, CODE, FORM }

/**
 * Which of the finders' answers a fill request is answered with, when more than one found
 * something on the screen. Free of Android classes, for the JVM tests.
 *
 * The field the person is in decides: a card field is a card form whatever else the screen holds,
 * and so is a contact field (but an email address, which a login's username is too, only when the
 * screen has no password). A "login" with an email address and no password beside two or more
 * contact details is a contact or checkout form, not a login. Then a login the person is in, then
 * a code field before a login that holds no focus, and the forms last.
 */
object FillChoice {
    fun <T> choose(login: LoginFields<T>?, code: FoundFields<T>, card: FoundForm<T>?, identity: FoundForm<T>?): Fill? {
        val loginFound = login != null && !login.isEmpty
        val hasPassword = loginFound && (login!!.password != null || login.newPasswords.isNotEmpty())
        if (card?.focused != null) return Fill.FORM
        val identityFocus = identity?.focused
        if (identityFocus != null && !hasPassword && identityFocus != FormKind.EMAIL) return Fill.FORM
        if (loginFound && !hasPassword && identity != null && identity.kinds.size >= 2) return Fill.FORM
        if (loginFound && (login!!.focused != null || code.fields.isEmpty())) return Fill.LOGIN
        if (code.fields.isEmpty()) return if (card != null || identity != null) Fill.FORM else null
        return Fill.CODE
    }
}

/** The name a refused part is logged under. Android sends it to logcat; a JVM test can listen to it. */
internal const val FILL_LOG = "KemlockAutofill"

private val fillLog: Logger = Logger.getLogger(FILL_LOG)

/**
 * What [make] gives, or null when Android refuses it: one refused part of a fill reply never costs the rest. The refusal
 * is logged by its kind alone, since what it says may quote a site or a name.
 */
fun <T> optionalPart(make: () -> T): T? = try {
    make()
} catch (refused: RuntimeException) {
    fillLog.warning("Android refused a part of a fill reply: ${refused.javaClass.name}")
    null
}

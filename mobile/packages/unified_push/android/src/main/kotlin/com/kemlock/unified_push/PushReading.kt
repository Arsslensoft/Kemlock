package com.kemlock.unified_push

/** What a push message asks of the app: a sync, to say that a device asks to sign in, or nothing. */
enum class Asked { SYNC, APPROVAL, NOTHING }

private val APPROVAL = Regex(""""type"\s*:\s*"approval"""")
private val EXPIRES = Regex(""""exp"\s*:\s*(\d{1,12})\b""")

/**
 * Reads a message: `{"type":"sync"}` or `{"type":"approval","exp":<unix seconds>}`. Only one the connector
 * [decrypted] can be a sign-in request, since only the account's server holds the keys; anything else, empty or
 * unreadable, means "sync now". A request that is over by [now] (milliseconds) asks for nothing.
 */
fun readPush(content: ByteArray, decrypted: Boolean, now: Long): Asked {
    if (!decrypted) return Asked.SYNC
    val text = content.decodeToString()
    if (!APPROVAL.containsMatchIn(text)) return Asked.SYNC
    val expires = EXPIRES.find(text)?.groupValues?.get(1)?.toLong() ?: return Asked.SYNC
    return if (expires * 1000 > now) Asked.APPROVAL else Asked.NOTHING
}

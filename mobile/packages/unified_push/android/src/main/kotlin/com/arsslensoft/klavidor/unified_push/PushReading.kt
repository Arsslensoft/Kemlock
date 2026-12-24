package com.arsslensoft.klavidor.unified_push

private val APPROVAL = Regex(""""type"\s*:\s*"approval"""")
/** How long a sign-in request stands on the server, in milliseconds. */
private const val STANDS_FOR = 15 * 60 * 1000L

private val EXPIRES = Regex(""""exp"\s*:\s*(\d{1,12})\b""")

/**
 * Reads a message: `{"type":"sync"}` or `{"type":"approval","exp":<unix seconds>}`. The time in milliseconds until which
 * a device's request to sign in stands, or null for a message that means "sync now": a sync, one that is empty or
 * unreadable, one the connector did not [decrypted] (only the account's server holds the keys), and a request that is
 * over by [now], since the server sends no sync beside a request. At most a request's whole time from [now], so that a
 * phone whose clock is slow doesn't keep the notice for hours.
 */
fun approvalUntil(content: ByteArray, decrypted: Boolean, now: Long): Long? {
    if (!decrypted) return null
    val text = content.decodeToString()
    if (!APPROVAL.containsMatchIn(text)) return null
    val expires = EXPIRES.find(text)?.groupValues?.get(1)?.toLong() ?: return null
    return (expires * 1000).takeIf { it > now }?.coerceAtMost(now + STANDS_FOR)
}

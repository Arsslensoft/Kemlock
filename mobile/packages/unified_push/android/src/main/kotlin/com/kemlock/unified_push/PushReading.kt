package com.kemlock.unified_push

private val APPROVAL = Regex(""""type"\s*:\s*"approval"""")
private val EXPIRES = Regex(""""exp"\s*:\s*(\d{1,12})\b""")

/**
 * Reads a message: `{"type":"sync"}` or `{"type":"approval","exp":<unix seconds>}`. The time in milliseconds until which
 * a device's request to sign in stands, or null for a message that means "sync now": a sync, one that is empty or
 * unreadable, one the connector did not [decrypted] (only the account's server holds the keys), and a request that is
 * over by [now], since the server sends no sync beside a request.
 */
fun approvalUntil(content: ByteArray, decrypted: Boolean, now: Long): Long? {
    if (!decrypted) return null
    val text = content.decodeToString()
    if (!APPROVAL.containsMatchIn(text)) return null
    val expires = EXPIRES.find(text)?.groupValues?.get(1)?.toLong() ?: return null
    return (expires * 1000).takeIf { it > now }
}

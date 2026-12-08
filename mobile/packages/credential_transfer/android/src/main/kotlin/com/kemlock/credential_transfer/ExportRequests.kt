package com.kemlock.credential_transfer

/** What answers an export request: the exported activity, which writes the reply and ends. */
interface ExportReplier {
    /**
     * Writes [payload], the CXF JSON as UTF-8, to the importer and ends, then calls [done] on the main thread with whether the
     * write worked. The write runs off the main thread, and [payload] is zeroed when it is over, whatever it did.
     */
    fun answer(payload: ByteArray, done: (Boolean) -> Unit)

    /** Ends with a cancel: nothing is sent. */
    fun refuse()
}

/** A request that passed [ExportCheck], waiting for the person: who asked, for which vault and kinds. */
class PendingExport(
    /** Made for this request; Dart answers with it. Not the entry's secret id. */
    val id: String,
    val vaultId: String,
    /** The package the system says is importing. */
    val packageName: String,
    /** Its name as the phone shows it, or the package name when it has none. */
    val label: String,
    /** The credential types it asked for. */
    val types: Set<String>,
) {
    fun toMap(): Map<String, Any?> = mapOf("id" to id, "vaultId" to vaultId, "package" to packageName, "app" to label, "types" to types.toList())

    /** Never the types' contents; the id is a handle only. */
    override fun toString() = "PendingExport($packageName)"
}

/**
 * The one export request waiting for the person, in memory only (main thread only). A request is
 * never kept past the process or the activity that holds it: if either goes, so does it, and the
 * importer got a cancel. A newer request replaces an older, which is cancelled.
 */
object ExportRequests {
    private var current: Pair<PendingExport, ExportReplier>? = null

    /** Told of each request as it arrives, while Dart listens. */
    var onRequest: ((PendingExport) -> Unit)? = null

    /** Holds [request], cancelling the one held before, and tells Dart. */
    fun open(request: PendingExport, replier: ExportReplier) {
        val before = current
        current = request to replier
        if (before != null && before.second !== replier) before.second.refuse()
        onRequest?.invoke(request)
    }

    /** The request waiting, if any. */
    fun pending(): PendingExport? = current?.first

    /**
     * Gives [payload] to the importer of request [id], and calls [done] with whether it was written. False, with [done] never
     * called and [payload] untouched for the caller to wipe, when [id] isn't the one waiting. The request is no longer
     * waiting from here: a second answer, or a refusal, finds it gone while the write runs.
     */
    fun answer(id: String, payload: ByteArray, done: (Boolean) -> Unit): Boolean {
        val (request, replier) = current ?: return false
        if (request.id != id) return false
        current = null
        replier.answer(payload, done)
        return true
    }

    /** Cancels request [id]. False when it isn't the one waiting. */
    fun refuse(id: String): Boolean {
        val (request, replier) = current ?: return false
        if (request.id != id) return false
        current = null
        replier.refuse()
        return true
    }

    /** [replier] ended by itself: its request, if it is the one held, is forgotten. */
    fun closed(replier: ExportReplier) {
        if (current?.second === replier) current = null
    }
}

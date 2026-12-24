package com.arsslensoft.klavidor.credential_transfer

/**
 * Runs asynchronous tasks one after another, in the order they were queued: a task starts only when the one before has called its
 * `done`. Main thread only, as the plugin's method calls and the library's callbacks are.
 *
 * It is what keeps two quick `registerExports` calls (or a register and a clear) from overlapping: each issues secret ids,
 * hands the entries to the system and, when the system has them, commits the ids, and with two in flight a slower first one could
 * commit its ids after the second's, so that the system lists the entries of one registration while Klavidor knows the ids of the
 * other, and every pick of Klavidor in another app's list is refused.
 */
class SerialQueue {
    private val waiting = ArrayDeque<(() -> Unit) -> Unit>()
    private var running = false

    /**
     * Queues [task], which gets a `done` to call exactly once when it has finished, whichever way it ended (a second call
     * is ignored). A task that throws before calling `done` counts as finished, so that one failure never stops the queue,
     * and the exception is not rethrown: a task reports its own failures.
     */
    fun enqueue(task: (done: () -> Unit) -> Unit) {
        waiting.addLast(task)
        if (!running) next()
    }

    /** Whether a task is running or waiting. */
    val busy: Boolean get() = running || waiting.isNotEmpty()

    private fun next() {
        val task = waiting.removeFirstOrNull()
        if (task == null) {
            running = false
            return
        }
        running = true
        var finished = false
        val done = {
            if (!finished) {
                finished = true
                next()
            }
        }
        try {
            task(done)
        } catch (_: Exception) {
            done()
        }
    }
}

package com.arsslensoft.klavidor.credential_transfer

import java.util.concurrent.Executor

/**
 * How an export's payload is written to the importer without blocking the main thread and without keeping the bytes: the
 * write runs on [run]'s background executor (it reads and writes through the importer's content URI, which can be slow
 * and can fail with anything an I/O call throws), the payload is zeroed whether the write worked or not, and the result
 * is reported on the main executor, where the activity sets its result and ends and the plugin answers Dart. Written without Android's
 * services so that JVM tests can run it with direct executors.
 */
object ExportAnswer {
    /**
     * Calls [write] with [payload] on [background], zeroes [payload] afterwards, then calls [done] on [main] with
     * whether [write] returned. Whatever [write] throws, an `Exception` of any kind (not only a `RuntimeException`, as an
     * `IOException` is not one) or an error, is a failed write and never leaves the thread: a request left with no answer
     * would hold the importer and Dart for ever. Nothing of the exception is kept, as its text could name what was
     * being written. [done] is called exactly once, also when [background] refuses the work.
     */
    fun run(background: Executor, main: Executor, payload: ByteArray, write: (ByteArray) -> Unit, done: (Boolean) -> Unit) {
        try {
            background.execute {
                val written = try {
                    write(payload)
                    true
                } catch (_: Throwable) {
                    false
                } finally {
                    payload.fill(0)
                }
                main.execute { done(written) }
            }
        } catch (_: RuntimeException) {
            // The executor is shut down or full: the write never ran
            payload.fill(0)
            main.execute { done(false) }
        }
    }
}

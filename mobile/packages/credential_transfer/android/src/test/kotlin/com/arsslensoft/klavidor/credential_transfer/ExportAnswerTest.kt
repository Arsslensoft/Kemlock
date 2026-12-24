package com.arsslensoft.klavidor.credential_transfer

import java.io.FileNotFoundException
import java.io.IOException
import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The write of an export's payload: off the main thread, never kept, and always reported (review finding M2). */
class ExportAnswerTest {
    /** Runs a task the moment it is given, and notes the thread it ran on. */
    private class Direct(private val name: String, private val log: MutableList<String>) : Executor {
        override fun execute(command: Runnable) {
            log += name
            command.run()
        }
    }

    private val log = mutableListOf<String>()
    private val background = Direct("background", log)
    private val main = Direct("main", log)

    private fun payload() = "{\"password\":\"hunter2\"}".toByteArray(Charsets.UTF_8)

    @Test
    fun writesOnTheBackgroundExecutorAndReportsOnTheMainOne() {
        val written = mutableListOf<String>()
        var result: Boolean? = null

        ExportAnswer.run(background, main, payload(), { written += String(it, Charsets.UTF_8) }, { result = it })

        assertEquals(listOf("{\"password\":\"hunter2\"}"), written)
        assertEquals(listOf("background", "main"), log)
        assertEquals(true, result)
    }

    @Test
    fun zeroesThePayloadAfterAWrite() {
        val bytes = payload()

        ExportAnswer.run(background, main, bytes, { }, { })

        assertArrayEquals(ByteArray(bytes.size), bytes)
    }

    @Test
    fun zeroesThePayloadWhenTheWriteFails() {
        val bytes = payload()
        var result: Boolean? = null

        ExportAnswer.run(background, main, bytes, { throw IOException("the importer closed it") }, { result = it })

        assertArrayEquals(ByteArray(bytes.size), bytes)
        assertEquals(false, result)
    }

    @Test
    fun aFailureOfAnyKindOfExceptionIsAFailedWriteNotACrash() {
        // Not a RuntimeException: Kotlin doesn't check them, but the library's I/O does throw them
        val failures = listOf<Throwable>(IOException("a"), FileNotFoundException("b"), IllegalStateException("c"), SecurityException("d"), OutOfMemoryError())
        for (failure in failures) {
            var result: Boolean? = null

            ExportAnswer.run(background, main, payload(), { throw failure }, { result = it })

            assertEquals(failure.toString(), false, result)
        }
    }

    @Test
    fun reportsExactlyOnceWhateverHappens() {
        var reports = 0

        ExportAnswer.run(background, main, payload(), { throw IOException() }, { reports++ })
        ExportAnswer.run(background, main, payload(), { }, { reports++ })

        assertEquals(2, reports)
    }

    @Test
    fun anExecutorThatRefusesTheWorkIsAFailedWriteWithTheBytesZeroed() {
        val refusing = Executor { throw RejectedExecutionException() }
        val bytes = payload()
        var result: Boolean? = null

        ExportAnswer.run(refusing, main, bytes, { error("never written") }, { result = it })

        assertEquals(false, result)
        assertTrue(bytes.all { it == 0.toByte() })
    }

    @Test
    fun saysNothingOfTheDataInWhatItReports() {
        // The callback gets a flag and nothing else: there is no message to carry what was being written
        var seen: Any? = null

        ExportAnswer.run(background, main, payload(), { throw IOException("hunter2 was in the text") }, { seen = it })

        assertEquals(false, seen)
    }
}

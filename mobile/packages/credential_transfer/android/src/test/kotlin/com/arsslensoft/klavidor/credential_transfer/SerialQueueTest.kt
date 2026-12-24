package com.arsslensoft.klavidor.credential_transfer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Registrations one after another, in the order asked (review finding L7). */
class SerialQueueTest {
    private val queue = SerialQueue()
    private val log = mutableListOf<String>()

    /** A task that notes its start and holds until the test calls [Held.finish], as a registration waiting for the system does. */
    private inner class Held(private val name: String) {
        private var done: (() -> Unit)? = null

        val task: (() -> Unit) -> Unit = { done ->
            log += "start $name"
            this.done = done
        }

        fun finish() {
            log += "end $name"
            done?.invoke()
        }
    }

    @Test
    fun runsATaskAtOnceWhenNothingIsRunning() {
        queue.enqueue { done ->
            log += "ran"
            done()
        }

        assertEquals(listOf("ran"), log)
        assertFalse(queue.busy)
    }

    @Test
    fun startsASecondTaskOnlyWhenTheFirstHasFinished() {
        val first = Held("first")
        val second = Held("second")

        queue.enqueue(first.task)
        queue.enqueue(second.task)

        assertEquals(listOf("start first"), log)
        assertTrue(queue.busy)

        first.finish()
        assertEquals(listOf("start first", "end first", "start second"), log)

        second.finish()
        assertEquals(listOf("start first", "end first", "start second", "end second"), log)
        assertFalse(queue.busy)
    }

    @Test
    fun keepsTheOrderTheTasksWereQueuedIn() {
        val tasks = (1..4).map { Held("task $it") }

        tasks.forEach { queue.enqueue(it.task) }
        tasks.forEach { it.finish() }

        assertEquals((1..4).flatMap { listOf("start task $it", "end task $it") }, log)
    }

    @Test
    fun aSlowFirstRegistrationCanNotFinishAfterTheSecondHasStarted() {
        // The race the queue closes: two registrations in flight, and the first committed last
        val first = Held("first")
        val second = Held("second")
        queue.enqueue(first.task)
        queue.enqueue(second.task)

        assertFalse("the second must not start while the first is out", "start second" in log)
        first.finish()

        assertTrue(log.indexOf("end first") < log.indexOf("start second"))
    }

    @Test
    fun ignoresASecondDoneFromTheSameTask() {
        val first = Held("first")
        val second = Held("second")
        val third = Held("third")
        queue.enqueue(first.task)
        queue.enqueue(second.task)
        queue.enqueue(third.task)

        first.finish()
        first.finish()

        // The second runs, and the third still waits for it
        assertEquals(listOf("start first", "end first", "start second", "end first"), log)
    }

    @Test
    fun aTaskThatThrowsCountsAsFinishedAndDoesNotStopTheQueue() {
        val later = Held("later")

        queue.enqueue { throw IllegalStateException("broke before calling done") }
        queue.enqueue(later.task)

        assertEquals(listOf("start later"), log)
    }

    @Test
    fun aTaskThatFinishesAtOnceLetsTheNextOneRunAtOnce() {
        queue.enqueue { done ->
            log += "a"
            done()
        }
        queue.enqueue { done ->
            log += "b"
            done()
        }

        assertEquals(listOf("a", "b"), log)
    }
}

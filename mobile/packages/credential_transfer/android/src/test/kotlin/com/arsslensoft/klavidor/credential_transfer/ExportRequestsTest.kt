package com.arsslensoft.klavidor.credential_transfer

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The one request that waits for the person, and who answers it (task 8.4). */
class ExportRequestsTest {
    private class Replier(private val writes: Boolean = true) : ExportReplier {
        val answers = mutableListOf<String>()
        var refused = 0

        override fun answer(payload: ByteArray, done: (Boolean) -> Unit): Boolean {
            answers += String(payload, Charsets.UTF_8)
            done(writes)
            return true
        }

        override fun refuse() {
            refused++
        }
    }

    private fun request(id: String) = PendingExport(id, "main", "com.example.importer", "Importer", setOf("basic-auth"))

    /** Answers request [id] with [json], and says whether the request took it. */
    private fun answer(id: String, json: String, done: (Boolean) -> Unit = {}): Boolean =
        ExportRequests.answer(id, json.toByteArray(Charsets.UTF_8), done)

    @After
    fun forget() {
        ExportRequests.onRequest = null
        ExportRequests.onClosed = null
        ExportRequests.pending()?.let { ExportRequests.refuse(it.id) }
    }

    @Test
    fun holdsARequestAndTellsDart() {
        val told = mutableListOf<PendingExport>()
        ExportRequests.onRequest = { told += it }
        val replier = Replier()

        ExportRequests.open(request("a"), replier)

        assertEquals("a", ExportRequests.pending()?.id)
        assertEquals(listOf("a"), told.map { it.id })
    }

    @Test
    fun answersOnlyTheRequestItWasAskedFor() {
        val replier = Replier()
        ExportRequests.open(request("a"), replier)

        assertFalse(answer("b", "{}"))
        assertTrue(replier.answers.isEmpty())

        assertTrue(answer("a", "{\"x\":1}"))
        assertEquals(listOf("{\"x\":1}"), replier.answers)
        assertNull(ExportRequests.pending())
    }

    @Test
    fun answersOnce() {
        val replier = Replier()
        ExportRequests.open(request("a"), replier)

        assertTrue(answer("a", "{}"))
        assertFalse(answer("a", "{}"))

        assertEquals(1, replier.answers.size)
    }

    @Test
    fun aNewerRequestCancelsTheOlder() {
        val first = Replier()
        val second = Replier()
        ExportRequests.open(request("a"), first)

        ExportRequests.open(request("b"), second)

        assertEquals(1, first.refused)
        assertFalse(answer("a", "{}"))
        assertEquals("b", ExportRequests.pending()?.id)
    }

    @Test
    fun refusingEndsTheRequestWithACancel() {
        val replier = Replier()
        ExportRequests.open(request("a"), replier)

        assertFalse(ExportRequests.refuse("b"))
        assertTrue(ExportRequests.refuse("a"))

        assertEquals(1, replier.refused)
        assertTrue(replier.answers.isEmpty())
        assertNull(ExportRequests.pending())
    }

    @Test
    fun aRequestWhoseActivityEndedIsForgotten() {
        val replier = Replier()
        ExportRequests.open(request("a"), replier)

        ExportRequests.closed(replier)

        assertNull(ExportRequests.pending())
        assertFalse(answer("a", "{}"))
    }

    @Test
    fun anotherActivityEndingLeavesTheRequestAlone() {
        ExportRequests.open(request("a"), Replier())

        ExportRequests.closed(Replier())

        assertEquals("a", ExportRequests.pending()?.id)
    }

    @Test
    fun tellsDartWhereTheImporterCameFromAndWhetherItIsAProvider() {
        val plain = request("a").toMap()
        assertEquals(true, plain["fromStore"])
        assertNull(plain["provider"])

        val warned = PendingExport("b", "main", "com.example.importer", "Importer", setOf("totp"), fromStore = false, provider = false).toMap()
        assertEquals(false, warned["fromStore"])
        assertEquals(false, warned["provider"])
        assertEquals(setOf("id", "vaultId", "package", "app", "types", "fromStore", "provider"), warned.keys)
    }

    @Test
    fun saysNothingOfTheDataWhenPrinted() {
        assertEquals("PendingExport(com.example.importer)", request("a").toString())
    }

    @Test
    fun tellsTheCallerWhetherTheWriteWorked() {
        val results = mutableListOf<Boolean>()
        ExportRequests.open(request("a"), Replier(writes = false))

        assertTrue(answer("a", "{}") { results += it })

        assertEquals(listOf(false), results)
    }

    @Test
    fun aRequestBeingWrittenIsNoLongerWaitingSoItCanNotBeAnsweredOrRefusedAgain() {
        var finish: (Boolean) -> Unit = {}
        val replier = object : ExportReplier {
            override fun answer(payload: ByteArray, done: (Boolean) -> Unit): Boolean {
                finish = done
                return true
            }

            override fun refuse() = error("a write under way is not cancelled")
        }
        ExportRequests.open(request("a"), replier)
        val results = mutableListOf<Boolean>()

        assertTrue(answer("a", "{}") { results += it })

        assertNull(ExportRequests.pending())
        assertFalse(answer("a", "{}"))
        assertFalse(ExportRequests.refuse("a"))
        assertTrue(results.isEmpty())
        finish(true)
        assertEquals(listOf(true), results)
    }

    @Test
    fun reportsARequestWhoseReplierAlreadyEndedAsGoneNotAsAFailedWrite() {
        val replier = object : ExportReplier {
            override fun answer(payload: ByteArray, done: (Boolean) -> Unit): Boolean {
                payload.fill(0)
                return false
            }

            override fun refuse() {}
        }
        ExportRequests.open(request("a"), replier)
        var called = false

        assertFalse(answer("a", "{}") { called = true })

        assertFalse(called)
    }

    @Test
    fun doesNotCallDoneForARequestThatIsNotThere() {
        var called = false

        assertFalse(answer("nothing", "{}") { called = true })

        assertFalse(called)
    }

    @Test
    fun tellsDartWhenARequestEndsOnItsOwn() {
        val closed = mutableListOf<String>()
        ExportRequests.onClosed = { closed += it }
        val replier = Replier()
        ExportRequests.open(request("a"), replier)

        // Back, or the importer's task going away
        ExportRequests.closed(replier)

        assertEquals(listOf("a"), closed)
        assertNull(ExportRequests.pending())
    }

    @Test
    fun tellsDartWhenANewerRequestReplacesTheOlder() {
        val closed = mutableListOf<String>()
        ExportRequests.onClosed = { closed += it }
        ExportRequests.open(request("a"), Replier())

        ExportRequests.open(request("b"), Replier())

        assertEquals(listOf("a"), closed)
    }

    @Test
    fun saysNothingWhenDartAnsweredOrRefusedTheRequestItself() {
        val closed = mutableListOf<String>()
        ExportRequests.onClosed = { closed += it }
        val first = Replier()
        ExportRequests.open(request("a"), first)
        assertTrue(answer("a", "{}"))
        // The activity ends after its answer, and finds the request gone
        ExportRequests.closed(first)
        val second = Replier()
        ExportRequests.open(request("b"), second)
        assertTrue(ExportRequests.refuse("b"))
        ExportRequests.closed(second)

        assertTrue(closed.isEmpty())
    }

    @Test
    fun saysNothingWhenAnotherActivityEnds() {
        val closed = mutableListOf<String>()
        ExportRequests.onClosed = { closed += it }
        ExportRequests.open(request("a"), Replier())

        ExportRequests.closed(Replier())

        assertTrue(closed.isEmpty())
        assertEquals("a", ExportRequests.pending()?.id)
    }
}

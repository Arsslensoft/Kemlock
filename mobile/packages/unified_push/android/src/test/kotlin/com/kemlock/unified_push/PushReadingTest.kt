package com.kemlock.unified_push

import org.junit.Assert.assertEquals
import org.junit.Test

/** What a push message asks for: only a decrypted, unexpired one says that a device asks to sign in. */
class PushReadingTest {
    private val now = 1_900_000_000_000L

    private fun read(text: String, decrypted: Boolean = true) = readPush(text.encodeToByteArray(), decrypted, now)

    @Test
    fun aDecryptedSyncIsASync() {
        assertEquals(Asked.SYNC, read("""{"type":"sync"}"""))
    }

    @Test
    fun aDecryptedApprovalThatStillStandsIsASignInRequest() {
        assertEquals(Asked.APPROVAL, read("""{"type":"approval","exp":1900000001}"""))
    }

    @Test
    fun anApprovalThatIsOverAsksForNothing() {
        assertEquals(Asked.NOTHING, read("""{"type":"approval","exp":1900000000}"""))
        assertEquals(Asked.NOTHING, read("""{"type":"approval","exp":1}"""))
    }

    @Test
    fun aMessageThatWasNotDecryptedIsNeverASignInRequest() {
        assertEquals(Asked.SYNC, read("""{"type":"approval","exp":1900000001}""", decrypted = false))
    }

    @Test
    fun anythingElseIsASync() {
        assertEquals(Asked.SYNC, read(""))
        assertEquals(Asked.SYNC, read("junk"))
        assertEquals(Asked.SYNC, read("""{"type":"other"}"""))
        assertEquals(Asked.SYNC, read("""{"type":"approval"}"""))
        assertEquals(Asked.SYNC, read("""{"type":"approval","exp":99999999999999999999}"""))
    }
}

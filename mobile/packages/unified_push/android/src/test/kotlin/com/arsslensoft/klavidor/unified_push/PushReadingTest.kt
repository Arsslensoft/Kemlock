package com.arsslensoft.klavidor.unified_push

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** What a push message asks for: only a decrypted, unexpired one says that a device asks to sign in. */
class PushReadingTest {
    private val now = 1_900_000_000_000L

    private fun read(text: String, decrypted: Boolean = true) = approvalUntil(text.encodeToByteArray(), decrypted, now)

    @Test
    fun aDecryptedSyncIsASync() {
        assertNull(read("""{"type":"sync"}"""))
    }

    @Test
    fun aDecryptedApprovalThatStillStandsIsASignInRequest() {
        assertEquals(1_900_000_001_000L, read("""{"type":"approval","exp":1900000001}"""))
    }

    @Test
    fun aRequestThatSeemsToEndHoursAwayStandsForItsWholeTimeOnly() {
        assertEquals(now + 15 * 60 * 1000, read("""{"type":"approval","exp":1900021600}"""))
    }

    @Test
    fun anApprovalThatIsOverIsASync() {
        assertNull(read("""{"type":"approval","exp":1900000000}"""))
        assertNull(read("""{"type":"approval","exp":1}"""))
    }

    @Test
    fun aMessageThatWasNotDecryptedIsNeverASignInRequest() {
        assertNull(read("""{"type":"approval","exp":1900000001}""", decrypted = false))
    }

    @Test
    fun anythingElseIsASync() {
        assertNull(read(""))
        assertNull(read("junk"))
        assertNull(read("""{"type":"other"}"""))
        assertNull(read("""{"type":"approval"}"""))
        assertNull(read("""{"type":"approval","exp":99999999999999999999}"""))
    }
}

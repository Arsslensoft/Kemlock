package com.kemlock.app.autofill

import com.kemlock.app.passkeys.P256
import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Test

class AutofillStoreTest {
    @Test
    fun picksSayANewIdOnceAndAPickForTheOldOneMadeLaterIsItsOwn() {
        val pair = P256.newKeyPair()
        val point = P256.point(pair.public)
        val scalar = P256.scalar(pair.private)
        val dek = AutofillDek(scalar, P256.pkcs8(scalar, point), point)
        val dir = Files.createTempDirectory("autofill").toFile()
        try {
            File(dir, "main.copy").writeText(dek.seal("""{"v":1,"vault":"main","accounts":[]}""".toByteArray()))
            fun line(host: String, account: String) =
                dek.seal(Pick("main", Target.web(host), account).toJson().toByteArray()) + "\n"
            val picks = File(dir, "main.picks")
            picks.writeText(line("acme.test", "l1"))
            val store = AutofillStore(dir)

            store.renameIds("main", mapOf("l1" to "l2"))
            store.renameIds("main", mapOf("l2" to "l3"))
            assertEquals(listOf("l3"), store.openWith(dek).picks.map { it.account })

            // The old id is an item again, and a pick made for it stays its own
            picks.appendText(line("other.test", "l1"))
            assertEquals(listOf("l3", "l1"), store.openWith(dek).picks.map { it.account })
        } finally {
            dir.deleteRecursively()
        }
    }
}

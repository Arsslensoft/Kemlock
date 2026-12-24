package com.arsslensoft.klavidor.autofill

import com.arsslensoft.klavidor.passkeys.P256
import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class AutofillStoreTest {
    @Test
    fun aDamagedCopyLeavesTheOtherVaultsToFillFrom() {
        val pair = P256.newKeyPair()
        val point = P256.point(pair.public)
        val scalar = P256.scalar(pair.private)
        val dek = AutofillDek(scalar, P256.pkcs8(scalar, point), point)
        val dir = Files.createTempDirectory("autofill").toFile()
        try {
            val damaged = File(dir, "broken.copy")
            damaged.writeText("not an envelope")
            // One that decrypts but doesn't read
            File(dir, "unread.copy").writeText(dek.seal("{".toByteArray()))
            File(dir, "main.copy").writeText(dek.seal("""{"v":1,"vault":"main","accounts":[]}""".toByteArray()))
            File(dir, "main.picks").writeText(dek.seal(Pick("main", Target.web("acme.test"), "l1").toJson().toByteArray()) + "\n")
            val store = AutofillStore(dir)

            assertEquals(listOf("l1"), store.openWith(dek).picks.map { it.account })

            // With none that decrypts, the key doesn't open them, which is said
            File(dir, "unread.copy").delete()
            File(dir, "main.copy").delete()
            assertThrows(Exception::class.java) { store.openWith(dek) }
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun aVaultWithNoLoginYetStillReadsLoginForms() {
        val dir = Files.createTempDirectory("autofill").toFile()
        try {
            File(dir, "main.copy").writeText("sealed")
            File(dir, "main.index.json").writeText("""{"v":1,"vault":"main","accounts":[]}""")
            val store = AutofillStore(dir)
            assertEquals(false, store.readsLoginForms())

            // Saving on: the first login is saved from a form, though there is none to fill
            val takes = File(dir, "main.takes.json")
            takes.writeText("""{"v":1,"passkeys":false,"logins":true}""")
            assertEquals(false, store.fillsLogins())
            assertEquals(true, store.readsLoginForms())

            // So with suggesting alone, and not with passkeys alone
            takes.writeText("""{"v":1,"passkeys":false,"suggest":true}""")
            assertEquals(true, store.readsLoginForms())
            takes.writeText("""{"v":1,"passkeys":true}""")
            assertEquals(false, store.readsLoginForms())
        } finally {
            dir.deleteRecursively()
        }
    }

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

package com.arsslensoft.klavidor.credential_transfer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What the sheet warns about the importing app (review finding L4). */
class ImporterVettingTest {
    @Test
    fun anAppFromAStoreIsFromAStore() {
        for (store in listOf("com.android.vending", "com.sec.android.app.samsungapps", "org.fdroid.fdroid", "com.amazon.venezia")) {
            assertTrue(store, ImporterVetting.fromStore(store, systemApp = false))
        }
    }

    @Test
    fun anAppPutOnByHandIsNot() {
        // The package installer (a downloaded file), a browser, a file manager, adb (no installer), and an app the phone can't look up
        for (installer in listOf("com.google.android.packageinstaller", "com.android.packageinstaller", "com.android.chrome", "com.evil.store", "", null)) {
            assertFalse("$installer", ImporterVetting.fromStore(installer, systemApp = false))
        }
    }

    @Test
    fun anAppThatIsPartOfThePhoneIsTrustedWhateverInstalledIt() {
        assertTrue(ImporterVetting.fromStore(null, systemApp = true))
        assertTrue(ImporterVetting.fromStore("com.google.android.packageinstaller", systemApp = true))
    }

    @Test
    fun readsThePackagesOfComponentNames() {
        assertEquals(setOf("com.example.pm"), ImporterVetting.packagesOf("com.example.pm/com.example.pm.AutofillService"))
        assertEquals(setOf("com.example.pm"), ImporterVetting.packagesOf("com.example.pm/.AutofillService"))
        assertEquals(
            setOf("com.a", "com.b", "com.c"),
            ImporterVetting.packagesOf("com.a/.S, com.b/com.b.S:com.c/.S"),
        )
        assertEquals(emptySet<String>(), ImporterVetting.packagesOf(null))
        assertEquals(emptySet<String>(), ImporterVetting.packagesOf(""))
    }

    @Test
    fun anAppThatIsAnEnabledProviderIsOne() {
        val settings = listOf("com.other/.CredService", null, "com.example.pm/.AutofillService")

        assertEquals(true, ImporterVetting.isProvider("com.example.pm", settings))
        assertEquals(true, ImporterVetting.isProvider("com.other", settings))
    }

    @Test
    fun anAppNoSettingNamesIsNot() {
        assertEquals(false, ImporterVetting.isProvider("com.evil.app", listOf("com.other/.CredService", "com.example.pm/.AutofillService")))
        // A package whose name only starts like an enabled one
        assertEquals(false, ImporterVetting.isProvider("com.example", listOf("com.example.pm/.AutofillService")))
    }

    @Test
    fun saysNothingEitherWayWhenNoSettingCouldBeRead() {
        assertNull(ImporterVetting.isProvider("com.example.pm", listOf(null, null, null)))
        assertNull(ImporterVetting.isProvider("com.example.pm", listOf("", " ", null)))
        assertNull(ImporterVetting.isProvider("com.example.pm", emptyList()))
    }
}

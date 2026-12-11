package com.example.simcompanion.gateway.pairing

import java.security.KeyStoreException
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * [KeystoreSealer] opens the Keystore on first use, not when it is made. The product shell builds the call-audio route,
 * and with it a sealer, while it draws the home screen on the main thread (WS-SELFADB S6); only the route's own thread
 * reads the key. Robolectric has no `AndroidKeyStore`, so making a sealer here proves that nothing was opened; the
 * test's [FakeAndroidKeyStore] stands in for the Keystore where a record is sealed. Host-tested only.
 */
@RunWith(RobolectricTestRunner::class)
class KeystoreSealerTest {
    @After
    fun tearDown() = FakeAndroidKeyStore.uninstall()

    @Test
    fun makingASealerOpensNoKeystoreAndTheFirstUseDoes() {
        FakeAndroidKeyStore.uninstall()
        val sealer = KeystoreSealer("sc_test_wrap_v1")
        assertThrows("the first seal opens the Keystore, which this host does not have", KeyStoreException::class.java) {
            sealer.seal(byteArrayOf(1, 2, 3))
        }
    }

    @Test
    fun aRecordSealedAfterTheFirstUseOpensAgain() {
        FakeAndroidKeyStore.install()
        val sealer = KeystoreSealer("sc_test_wrap_v1")
        val plain = byteArrayOf(4, 5, 6, 7)
        assertArrayEquals(plain, sealer.open(sealer.seal(plain)))
    }
}

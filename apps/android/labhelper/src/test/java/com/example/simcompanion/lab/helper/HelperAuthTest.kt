package com.example.simcompanion.lab.helper

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.security.SecureRandom

/** Host test of the mutual challenge-response: both sides succeed with the shared token; a wrong token fails. */
class HelperAuthTest {
    private fun run(helperToken: String, appToken: String): Boolean {
        // Two pipes: helper→app and app→helper.
        val h2a = PipedOutputStream(); val a_in = DataInputStream(PipedInputStream(h2a))
        val a2h = PipedOutputStream(); val h_in = DataInputStream(PipedInputStream(a2h))
        val helperOut = DataOutputStream(h2a); val appOut = DataOutputStream(a2h)

        val appResult = arrayOfNulls<Boolean>(1)
        val appThread = Thread {
            val ours = ByteArray(16).also { SecureRandom().nextBytes(it) }
            appResult[0] = HelperAuth.appAuthenticate(a_in, appOut, appToken, ours)
        }
        appThread.start()

        val ours = ByteArray(16).also { SecureRandom().nextBytes(it) }
        val proof = HelperAuth.helperVerify(h_in, helperOut, helperToken, ours)
        if (proof != null) HelperAuth.writeProof(helperOut, proof)
        appThread.join(2000)
        return proof != null && appResult[0] == true
    }

    @Test fun sameTokenAuthenticatesBothWays() {
        assertTrue(run("0123456789abcdef", "0123456789abcdef"))
    }

    @Test fun wrongTokenFails() {
        assertFalse(run("0123456789abcdef", "ffffffffffffffff"))
    }

    @Test fun macIsLabelBound() {
        val t = "token"
        val a = ByteArray(16) { it.toByte() }
        val b = ByteArray(16) { (16 - it).toByte() }
        // Different labels (app vs helper) over the same nonces must differ: a reflected app answer is not a proof.
        val app = HelperAuth.mac(t, "sim-companion-lab app", a, b)
        val helper = HelperAuth.mac(t, "sim-companion-lab helper", a, b)
        assertFalse(app.contentEquals(helper))
    }
}

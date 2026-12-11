package com.example.simcompanion.callaudio

import com.example.simcompanion.selfadb.client.AdbConnectProof
import com.example.simcompanion.selfadb.client.AdbNotAuthorizedException
import com.example.simcompanion.selfadb.key.AdbPublicKey
import com.example.simcompanion.selfadb.pair.AdbMdns
import com.example.simcompanion.selfadb.pair.PairingException
import com.example.simcompanion.selfadb.pair.PairingFailure
import com.example.simcompanion.selfadb.pair.PeerInfo
import com.example.simcompanion.selfadb.tls.AdbTls
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.Closeable
import java.io.IOException
import java.security.cert.X509Certificate
import java.security.interfaces.RSAPublicKey

class SelfAdbClientTest {
    private val blobs = MemoryBlobStore()
    private val store = AdbIdentityStore(blobs, XorSealer())
    private val finder = FakeFinder()
    private val transport = FakeTransport()
    private val client = SelfAdbClient(store, finder, transport, label = "2Tell")
    private val adbdCert = AdbIdentityStore(MemoryBlobStore(), XorSealer()).identityForPairing().certificate
    private val impostorCert = AdbIdentityStore(MemoryBlobStore(), XorSealer()).identityForPairing().certificate

    class FakeConn : Closeable {
        var closed = false
        override fun close() {
            closed = true
        }
    }

    class FakeFinder : AdbServiceFinder {
        val ports = mutableMapOf<String, Int?>()
        val asked = mutableListOf<String>()
        override fun findOwnPort(type: String, timeoutMillis: Long): Int? {
            asked += type
            return ports[type]
        }
    }

    inner class FakeTransport : SelfAdbTransport<FakeConn> {
        var pairError: Exception? = null
        var connectError: Exception? = null
        var leaf: X509Certificate? = null
        val pairCalls = mutableListOf<Triple<Int, String, PeerInfo>>()
        val trusts = mutableListOf<AdbTls.ServerTrust>()
        val conns = mutableListOf<FakeConn>()

        override fun pair(port: Int, identity: AdbIdentityStore.Identity, code: ByteArray, myInfo: PeerInfo) {
            pairCalls += Triple(port, String(code, Charsets.US_ASCII), myInfo)
            pairError?.let { throw it }
        }

        override fun connect(port: Int, identity: AdbIdentityStore.Identity, trust: AdbTls.ServerTrust): SelfAdbTransport.Connected<FakeConn> {
            trusts += trust
            connectError?.let { throw it }
            // A pinned handshake against another key fails in TLS, as AdbTls's trust manager does.
            val cert = leaf ?: adbdCert
            if (trust is AdbTls.ServerTrust.Pinned && !trust.spkiSha256.contentEquals(AdbTls.spkiSha256(cert))) {
                throw ConnectPinMismatchException()
            }
            return SelfAdbTransport.Connected(FakeConn().also { conns += it }, cert)
        }
    }

    private fun paired() {
        finder.ports[AdbMdns.PAIRING_SERVICE] = 37_001
        assertSame(SelfAdbClient.PairResult.Paired, client.pair("123456"))
        finder.ports[AdbMdns.CONNECT_SERVICE] = 37_002
    }

    // ---- pairing ----

    @Test fun aCodeThatIsNotSixDigitsIsRefusedBeforeAnythingIsSent() {
        for (code in listOf("", "12345", "1234567", "12a456", " 123456", "١٢٣٤٥٦")) {
            assertSame(code, SelfAdbClient.PairResult.BadCode, client.pair(code))
        }
        assertTrue(finder.asked.isEmpty())
        assertTrue(transport.pairCalls.isEmpty())
        assertSame(AdbIdentityStore.Loaded.Absent, store.load())
    }

    @Test fun noPairingDialogOpenMeansNoPairingService() {
        assertSame(SelfAdbClient.PairResult.NoPairingService, client.pair("123456"))
        assertEquals(listOf(AdbMdns.PAIRING_SERVICE), finder.asked)
        assertTrue(transport.pairCalls.isEmpty())
        assertFalse(store.paired)
    }

    @Test fun aSuccessfulPairingSendsOurKeyWithTheLabelAndMarksItPaired() {
        finder.ports[AdbMdns.PAIRING_SERVICE] = 37_001
        assertSame(SelfAdbClient.PairResult.Paired, client.pair("654321"))
        val (port, code, info) = transport.pairCalls.single()
        assertEquals(37_001, port)
        assertEquals("654321", code)
        val id = store.pairedIdentity()!!
        assertEquals(PeerInfo.TYPE_RSA_PUB_KEY, info.type)
        assertEquals(AdbPublicKey.line(id.keyPair.public as RSAPublicKey, "2Tell"), info.text)
        assertTrue(store.paired)
    }

    @Test fun aWrongCodeAndOtherFailuresLeaveTheKeyUnpaired() {
        finder.ports[AdbMdns.PAIRING_SERVICE] = 37_001
        transport.pairError = PairingException(PairingFailure.DECRYPT, "bad code")
        assertSame(SelfAdbClient.PairResult.WrongCode, client.pair("111111"))
        assertFalse(store.paired)
        transport.pairError = PairingException(PairingFailure.PROTOCOL, "bad header")
        assertEquals(SelfAdbClient.PairResult.Failed(PairingFailure.PROTOCOL), client.pair("111111"))
        transport.pairError = IOException("reset")
        assertEquals(SelfAdbClient.PairResult.Failed(null), client.pair("111111"))
        assertFalse(store.paired)
        // The same key is offered again on the next try.
        assertEquals(1, transport.pairCalls.map { it.third.text }.distinct().size)
    }

    @Test fun pairingAgainClearsTheConnectPin() {
        paired()
        assertTrue(client.connect() is SelfAdbClient.ConnectResult.Connected)
        assertTrue(AdbConnectProof(store).hasPin())
        assertSame(SelfAdbClient.PairResult.Paired, client.pair("222222"))
        assertFalse("the user re-paired: the connect port is recorded afresh", AdbConnectProof(store).hasPin())
    }

    // ---- connecting ----

    @Test fun connectingBeforePairingIsNotPairedAndLooksForNothing() {
        assertSame(SelfAdbClient.ConnectResult.NotPaired, client.connect())
        assertTrue(finder.asked.isEmpty())
        store.identityForPairing() // a key that never finished pairing
        assertSame(SelfAdbClient.ConnectResult.NotPaired, client.connect())
        assertTrue(transport.trusts.isEmpty())
    }

    @Test fun noConnectServiceIsReportedAsSuch() {
        paired()
        finder.ports[AdbMdns.CONNECT_SERVICE] = null
        assertSame(SelfAdbClient.ConnectResult.NoConnectService, client.connect())
        assertTrue(transport.trusts.isEmpty())
    }

    @Test fun theFirstConnectTrustsAnyAndRecordsThenLaterConnectsArePinned() {
        paired()
        val first = client.connect() as SelfAdbClient.ConnectResult.Connected
        assertEquals(AdbConnectProof.Outcome.RECORDED, first.proof)
        assertSame(AdbTls.ServerTrust.Any, transport.trusts[0])
        val second = client.connect() as SelfAdbClient.ConnectResult.Connected
        assertEquals(AdbConnectProof.Outcome.CONFIRMED, second.proof)
        val pinned = transport.trusts[1] as AdbTls.ServerTrust.Pinned
        assertArrayEquals(AdbTls.spkiSha256(adbdCert), pinned.spkiSha256)
        assertFalse("the caller owns an open connection", second.connection.closed)
    }

    @Test fun anotherKeyOnTheConnectPortIsAProofMismatchAndThePinStays() {
        paired()
        client.connect()
        transport.leaf = impostorCert
        assertSame(SelfAdbClient.ConnectResult.ProofMismatch, client.connect())
        assertArrayEquals("the pin is not replaced by the impostor's", AdbTls.spkiSha256(adbdCert), store.loadConnectPin())
        assertTrue("still paired: the user decides to pair again", store.paired)
    }

    @Test fun aMismatchThatGotPastTlsIsClosedAndRefused() {
        // A transport that (wrongly) connected under a weaker trust: the proof still catches it, and the connection is closed.
        paired()
        client.connect()
        val weak = object : SelfAdbTransport<FakeConn> {
            val conn = FakeConn()
            override fun pair(port: Int, identity: AdbIdentityStore.Identity, code: ByteArray, myInfo: PeerInfo) = Unit
            override fun connect(port: Int, identity: AdbIdentityStore.Identity, trust: AdbTls.ServerTrust) =
                SelfAdbTransport.Connected(conn, impostorCert)
        }
        val c = SelfAdbClient(store, finder, weak, label = "2Tell")
        assertSame(SelfAdbClient.ConnectResult.ProofMismatch, c.connect())
        assertTrue(weak.conn.closed)
        assertArrayEquals(AdbTls.spkiSha256(adbdCert), store.loadConnectPin())
    }

    @Test fun anUnknownKeyIsNotAuthorizedAndOtherErrorsAreTransient() {
        paired()
        transport.connectError = AdbNotAuthorizedException("adbd did not accept our key")
        assertSame(SelfAdbClient.ConnectResult.NotAuthorized, client.connect())
        transport.connectError = IOException("connection reset")
        assertSame(SelfAdbClient.ConnectResult.Failed, client.connect())
        assertFalse("a failed connect records nothing", AdbConnectProof(store).hasPin())
        assertTrue(store.paired)
    }

    @Test fun forgetUnpairs() {
        paired()
        client.connect()
        client.forget()
        assertSame(SelfAdbClient.ConnectResult.NotPaired, client.connect())
        assertFalse(AdbConnectProof(store).hasPin())
    }

    // ---- small rules ----

    @Test fun theKeyLabelIsTheAppNameInPrintableAscii() {
        assertEquals("2Tell", SelfAdbClient.keyLabel("2Tell"))
        assertEquals("2Tell", SelfAdbClient.keyLabel("  2Tell\n"))
        assertEquals("callaudio", SelfAdbClient.keyLabel("تل"))
        assertEquals("callaudio", SelfAdbClient.keyLabel(null))
        assertEquals(48, SelfAdbClient.keyLabel("x".repeat(100)).length)
        assertFalse(SelfAdbClient.keyLabel("a\u0000b").contains('\u0000'))
    }

    @Test fun theGrantCommandTakesOnlyAPackageName() {
        assertEquals("pm grant com.example.simcompanion.gateway android.permission.WRITE_SECURE_SETTINGS",
            SelfAdbClient.grantWriteSecureSettingsCommand("com.example.simcompanion.gateway"))
        for (bad in listOf("", "gateway", "com.example; reboot", "com.example .x", "com.example\nx", "1com.x", "com..x")) {
            try {
                SelfAdbClient.grantWriteSecureSettingsCommand(bad)
                throw AssertionError("accepted '$bad'")
            } catch (expected: IllegalArgumentException) {
            }
        }
    }
}

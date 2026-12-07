package com.example.simcompanion.account

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.util.UUID

/** The service address rules, the sealed store, the installation id and the input checks (ADR-0013). */
class EndpointAndStorageTest {
    private companion object {
        const val ORIGIN = "https://accounts.example.test"
    }

    @Test
    fun `the release address is HTTPS only and nothing but an origin`() {
        assertEquals("https://accounts.example.test", ServiceEndpoint.release("https://Accounts.Example.Test/")!!.origin)
        assertEquals("https://accounts.example.test:8443", ServiceEndpoint.release(" https://accounts.example.test:8443 ")!!.origin)
        for (bad in listOf(
            "http://accounts.example.test", "http://127.0.0.1:8080", "https://user:pw@accounts.example.test",
            "https://accounts.example.test/api", "https://accounts.example.test/?x=1", "https://accounts.example.test/#t",
            "ftp://accounts.example.test", "", "   ", "https://", "accounts.example.test", "javascript:alert(1)",
            "https://accounts_example.test", "https://accounts.example.test:0",
        )) {
            assertNull(ServiceEndpoint.release(bad), "refused: '$bad'")
        }
        assertFalse(ServiceEndpoint.release("https://accounts.example.test")!!.isDevelopmentOverride)
    }

    @Test
    fun `a development server is the phone itself or the emulator host, and nothing else`() {
        for (ok in listOf("http://127.0.0.1:8080", "http://localhost:8080", "http://10.0.2.2:8080", "https://localhost:8443")) {
            val e = ServiceEndpoint.developmentServer(ok)
            assertTrue(e != null && e.isDevelopmentOverride, "allowed: $ok")
        }
        for (bad in listOf(
            "http://192.168.1.10:8080", "http://dev.example.test", "https://dev.example.test", "http://127.0.0.2",
            "http://localhost.example.test", "https://10.0.2.3", "https://user@localhost:8443", "http://localhost:8080/x",
        )) {
            assertNull(ServiceEndpoint.developmentServer(bad), "refused: $bad")
        }
    }

    @Test
    fun `the configured service is the build setting, empty by default`() {
        // account/build.gradle.kts compiles -Psimcompanion.accountBaseUrl in; the test build sets none.
        assertEquals("", ConfiguredService.BASE_URL)
        assertNull(ServiceEndpoint.configured(), "no build setting: no address, nothing is sent anywhere")
    }

    @Test
    fun `the user agent carries a version name and nothing else`() {
        val h = MemoryFile()
        val e = ServiceEndpoint.developmentServer("http://127.0.0.1:9")!!
        AccountClient.create(e, "0.0.1-p00-dev", TestSealer(), h, MemoryFile())
        for (bad in listOf("", "0.1 (Linux; Pixel 9)", "1".repeat(33), "0.1/x", "0.1\nX-Phone: 1")) {
            assertThrows(IllegalArgumentException::class.java, { AccountClient.create(e, bad, TestSealer(), h, MemoryFile()) }, bad)
        }
    }

    @Test
    fun `the sealed record names the server that issued it, and an older format is not used`() {
        val sealer = TestSealer()
        val file = MemoryFile()
        val store = SealedSessionStore(sealer, file)
        store.save(StoredSession(ORIGIN, "rt_" + "C".repeat(43), "2027-02-04T10:00:00Z"))
        val plain = sealer.open(file.bytes!!)!!.toString(Charsets.UTF_8)
        assertTrue(plain.contains("\"origin\":\"$ORIGIN\""), "origin sealed with the token")
        assertEquals(ORIGIN, store.load()!!.origin)
        // Version 1 (before review round 1) had no origin: such a record is deleted, never used.
        file.bytes = sealer.seal("{\"v\":1,\"refresh_token\":\"rt_${"D".repeat(43)}\",\"refresh_expires_at\":\"x\"}".toByteArray())
        assertNull(store.load())
        assertNull(file.bytes)
    }

    @Test
    fun `the refresh token is stored sealed, and an unreadable record is deleted`() {
        val sealer = TestSealer()
        val file = MemoryFile()
        val store = SealedSessionStore(sealer, file)
        val token = "rt_" + "A".repeat(43)
        store.save(StoredSession(ORIGIN, token, "2027-02-04T10:00:00Z"))
        assertFalse(file.bytes!!.toString(Charsets.ISO_8859_1).contains(token))
        assertEquals(token, store.load()!!.refreshToken)
        assertFalse(store.load().toString().contains(token))

        file.bytes = byteArrayOf(1, 2, 3)
        assertNull(store.load())
        assertNull(file.bytes, "deleted")
        assertTrue(sealer.destroyed > 0)
    }

    @Test
    fun `clearing deletes the record and its key`() {
        val sealer = TestSealer()
        val file = MemoryFile()
        val store = SealedSessionStore(sealer, file)
        store.save(StoredSession(ORIGIN, "rt_" + "B".repeat(43), "2027-02-04T10:00:00Z"))
        val copy = file.bytes!!
        store.clear()
        assertNull(file.bytes)
        file.bytes = copy // an old copy written back
        assertNull(store.load(), "an old copy does not open after the key was deleted")
    }

    @Test
    fun `the installation id is a random UUID v4, kept, and replaced when damaged`() {
        val file = MemoryFile()
        val id = FileInstallationId(file).get()
        assertTrue(FileInstallationId.V4.matches(id))
        assertEquals(id, FileInstallationId(file).get(), "kept for the installation")
        assertNotEquals(id, FileInstallationId(MemoryFile()).get(), "a new installation, a new id")
        file.bytes = "00000000-0000-0000-0000-000000000000".toByteArray()
        val replaced = FileInstallationId(file).get()
        assertTrue(FileInstallationId.V4.matches(replaced))
        assertThrows(IllegalStateException::class.java) {
            FileInstallationId(MemoryFile()) { UUID.nameUUIDFromBytes(byteArrayOf(1)) }.get() // version 3: not random
        }
    }

    @Test
    fun `input checks follow the server's password policy and read the emailed link`() {
        assertFalse(AccountInput.passwordAcceptable("a".repeat(11)))
        assertTrue(AccountInput.passwordAcceptable("a".repeat(12)))
        assertTrue(AccountInput.passwordAcceptable("a".repeat(128)))
        assertFalse(AccountInput.passwordAcceptable("a".repeat(129)))
        assertTrue(AccountInput.passwordAcceptable("🔑".repeat(12)), "code points, not UTF-16 units")
        assertFalse(AccountInput.passwordAcceptable("🔑".repeat(11)))
        assertTrue(AccountInput.emailPlausible(" user@example.com "))
        assertFalse(AccountInput.emailPlausible("user@"))
        assertFalse(AccountInput.emailPlausible("us er@example.com"))
        val t = "Abc-_" + "x".repeat(38)
        assertEquals(t, AccountInput.tokenFromLink("https://accounts.example.test/my/verify#t=$t"))
        assertEquals(t, AccountInput.tokenFromLink("  $t "))
        assertNull(AccountInput.tokenFromLink("https://accounts.example.test/my/verify"))
        assertNull(AccountInput.tokenFromLink("#t=short"))
        assertNull(AccountInput.tokenFromLink("#t=" + "ی".repeat(30)))
    }
}

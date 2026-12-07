package com.example.simcompanion.account

import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.put
import java.util.UUID

/**
 * Seals and opens small secrets with a key that never leaves the phone (the app: AES-256-GCM under a non-exportable
 * Android Keystore key of its own, as the pairing record's KeystoreSealer does; ADR-0013 "Storage").
 */
interface SecretSealer {
    fun seal(plaintext: ByteArray): ByteArray

    /** Null when [sealed] does not open (another key, a copied or damaged file). */
    fun open(sealed: ByteArray): ByteArray?

    /** Deletes the key: nothing sealed with it opens again. */
    fun destroy()
}

/** One file in app storage that is never backed up, replaced atomically. */
interface SecretFile {
    fun read(): ByteArray?
    fun write(bytes: ByteArray)
    fun delete()
}

/**
 * What survives a restart of the app: the refresh token, and the [origin] of the server that issued it. The access token
 * stays in memory; no password, ever. [AccountSession] uses the token only with a client for the same origin: after a
 * development server switch or a build with another service address, the phone counts as signed out and the token is
 * never sent to the other server.
 */
class StoredSession(val origin: String, val refreshToken: String, val refreshExpiresAt: String) {
    override fun toString(): String = "StoredSession(refresh=redacted, expiresAt=$refreshExpiresAt, origin=$origin)"
}

interface SessionStore {
    fun load(): StoredSession?
    fun save(session: StoredSession)
    fun clear()
}

/**
 * The refresh token sealed by [sealer] in [file] (`{"v":2,"origin":…,"refresh_token":…,"refresh_expires_at":…}`). A
 * record that does not open (after a reinstall the Keystore key is gone; a file copied from elsewhere never opens) or
 * has another format (version 1 had no origin) is deleted and treated as signed out. [clear] deletes the file and the
 * key.
 */
class SealedSessionStore(
    private val sealer: SecretSealer,
    private val file: SecretFile,
    private val log: AccountLogger = AccountLogger.NONE,
) : SessionStore {
    @Synchronized
    override fun load(): StoredSession? {
        val sealed = file.read() ?: return null
        val plain = sealer.open(sealed)
        val parsed = plain?.let { parse(it) }
        plain?.fill(0)
        if (parsed == null) {
            log.log(AccountLogLine(AccountEvent.STORE_UNREADABLE))
            clear()
        }
        return parsed
    }

    @Synchronized
    override fun save(session: StoredSession) {
        val plain = buildJsonObject {
            put("v", 2)
            put("origin", session.origin)
            put("refresh_token", session.refreshToken)
            put("refresh_expires_at", session.refreshExpiresAt)
        }.toString().toByteArray(Charsets.UTF_8)
        try {
            file.write(sealer.seal(plain))
        } finally {
            plain.fill(0)
        }
    }

    @Synchronized
    override fun clear() {
        file.delete()
        sealer.destroy()
    }

    private fun parse(bytes: ByteArray): StoredSession? = try {
        val o = Json.parseToJsonElement(bytes.toString(Charsets.UTF_8)) as? JsonObject
        val v = (o?.get("v") as? JsonPrimitive)?.intOrNull
        val origin = (o?.get("origin") as? JsonPrimitive)?.contentOrNull
        val token = (o?.get("refresh_token") as? JsonPrimitive)?.contentOrNull
        val exp = (o?.get("refresh_expires_at") as? JsonPrimitive)?.contentOrNull
        if (v == 2 && !origin.isNullOrEmpty() && token != null && token.length in 20..512 && exp != null) {
            StoredSession(origin, token, exp)
        } else {
            null
        }
    } catch (e: SerializationException) {
        null
    } catch (e: IllegalArgumentException) {
        null
    }
}

/** The installation id the server binds an app session to (ADR-0012 §9, ADR-0013 "Storage"). */
fun interface InstallationIdSource {
    fun get(): String
}

/**
 * A random UUID version 4, made once and kept in [file] (no-backup storage, so a reinstall or another phone gets a new
 * one). Never derived from hardware, IMEI, advertising ids, the SIM or the pairing. It is not a secret and is kept as
 * plain text; a file that does not hold a valid id is replaced by a new one (the next refresh then fails and the person
 * signs in again).
 */
class FileInstallationId(
    private val file: SecretFile,
    private val random: () -> UUID = UUID::randomUUID,
) : InstallationIdSource {
    @Synchronized
    override fun get(): String {
        file.read()?.toString(Charsets.UTF_8)?.trim()?.takeIf { V4.matches(it) }?.let { return it }
        val id = random().toString().lowercase()
        check(V4.matches(id)) { "not a random (version 4) UUID" }
        file.write(id.toByteArray(Charsets.UTF_8))
        return id
    }

    companion object {
        /** The server's own check (customer.go `reUUIDv4`). */
        val V4 = Regex("^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")
    }
}

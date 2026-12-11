package com.example.simcompanion.gateway.pairing

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import com.example.simcompanion.protocol.BlobStore
import com.example.simcompanion.protocol.RecordSealer
import java.io.File
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.ProviderException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec

/**
 * Seals the stored trust record (ADR-0007 decision 9, PROPOSED) with AES-256-GCM under a non-exportable Android
 * Keystore key: StrongBox when the phone has it, else the phone's default Keystore (TEE or software; [securityLevel]
 * says which, no hardware claim is made). The key needs no user authentication and no unlocked device, because the
 * gateway must serve the companion while its screen is locked; it is not in backups. Sealed form: format byte `1` ||
 * 12-byte IV (chosen by the Keystore) || ciphertext with its 16-byte tag; the associated data names the format.
 * The Keystore is opened on first use, not when the sealer is made: the product shell builds the call-audio route
 * (and so its sealer) while it draws the home screen on the main thread, and only the route's own thread reads the key.
 */
class KeystoreSealer(private val alias: String = "sc_trust_wrap_v1") : RecordSealer {
    private val keyStore: KeyStore by lazy { KeyStore.getInstance(PROVIDER).apply { load(null) } }

    private fun key(): SecretKey = (keyStore.getKey(alias, null) as? SecretKey) ?: generate(strongBox = true) ?: generate(strongBox = false)!!

    private fun generate(strongBox: Boolean): SecretKey? = try {
        val spec = KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .setIsStrongBoxBacked(strongBox)
            .build()
        KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER).apply { init(spec) }.generateKey()
    } catch (e: StrongBoxUnavailableException) {
        null
    } catch (e: ProviderException) {
        if (strongBox) null else throw e
    }

    /** Where the wrapping key lives: STRONGBOX, TRUSTED_ENVIRONMENT, SOFTWARE or UNKNOWN (diagnostics only). */
    fun securityLevel(): String = try {
        val k = key()
        val info = SecretKeyFactory.getInstance(k.algorithm, PROVIDER).getKeySpec(k, KeyInfo::class.java) as KeyInfo
        when (info.securityLevel) {
            KeyProperties.SECURITY_LEVEL_STRONGBOX -> "STRONGBOX"
            KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT -> "TRUSTED_ENVIRONMENT"
            KeyProperties.SECURITY_LEVEL_SOFTWARE -> "SOFTWARE"
            else -> "UNKNOWN"
        }
    } catch (e: GeneralSecurityException) {
        "UNKNOWN"
    }

    @Synchronized // the main thread saves while the link thread may open the record for a handshake
    override fun seal(plaintext: ByteArray): ByteArray {
        val c = Cipher.getInstance(TRANSFORMATION)
        c.init(Cipher.ENCRYPT_MODE, key())
        c.updateAAD(AAD)
        val ct = c.doFinal(plaintext)
        val iv = c.iv
        check(iv.size == IV_BYTES) { "unexpected IV size" }
        return byteArrayOf(FORMAT) + iv + ct
    }

    @Synchronized
    override fun open(sealed: ByteArray): ByteArray? {
        if (sealed.size < 1 + IV_BYTES + TAG_BYTES || sealed[0] != FORMAT) return null
        return try {
            val k = keyStore.getKey(alias, null) as? SecretKey ?: return null
            val c = Cipher.getInstance(TRANSFORMATION)
            c.init(Cipher.DECRYPT_MODE, k, GCMParameterSpec(TAG_BYTES * 8, sealed, 1, IV_BYTES))
            c.updateAAD(AAD)
            c.doFinal(sealed, 1 + IV_BYTES, sealed.size - 1 - IV_BYTES)
        } catch (e: GeneralSecurityException) {
            null
        } catch (e: ProviderException) {
            null
        }
    }

    /** Deletes the wrapping key: what was sealed with it can no longer be opened. */
    fun destroy() = keyStore.deleteEntry(alias)

    private companion object {
        const val PROVIDER = "AndroidKeyStore"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val FORMAT: Byte = 1
        const val IV_BYTES = 12
        const val TAG_BYTES = 16
        val AAD = "SimCompanion trust record v1".toByteArray()
    }
}

/** One file in no-backup app storage, replaced atomically (written to a temporary file, then renamed). */
class FileBlobStore(dir: File, name: String) : BlobStore {
    private val file = File(dir, name)
    private val tmp = File(dir, "$name.tmp")

    override fun read(): ByteArray? = if (file.isFile) file.readBytes() else null

    override fun write(bytes: ByteArray) {
        tmp.writeBytes(bytes)
        check(tmp.renameTo(file)) { "could not replace ${file.name}" }
    }

    override fun delete() {
        file.delete()
        tmp.delete()
    }
}

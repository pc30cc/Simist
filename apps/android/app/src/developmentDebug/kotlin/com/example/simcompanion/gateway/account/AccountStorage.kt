package com.example.simcompanion.gateway.account

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import android.util.AtomicFile
import com.example.simcompanion.account.SecretFile
import com.example.simcompanion.account.SecretSealer
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.ProviderException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Seals the account's refresh token (ADR-0013 "Storage") the way the pairing record is sealed (pairing/KeystoreStorage.kt,
 * ADR-0007 decision 9), with its own key: AES-256-GCM under a non-exportable Android Keystore key, StrongBox when the
 * phone has it, no user authentication. An unlocked-device requirement was considered (only the account screens use the
 * key, with the person at the phone) and left out until it is tried on phones without a secure lock screen (ADR-0013
 * open item). Keystore keys are not in backups, so a copied or restored file does not open. Sealed form: format byte `1` || 12-byte
 * IV || ciphertext with its 16-byte tag; the associated data names the format. Its own class (not KeystoreSealer) so the
 * account glue imports nothing from the pairing code.
 */
class AccountKeySealer(private val alias: String = "sc_account_wrap_v1") : SecretSealer {
    private val keyStore: KeyStore = KeyStore.getInstance(PROVIDER).apply { load(null) }

    private fun key(): SecretKey =
        (keyStore.getKey(alias, null) as? SecretKey) ?: generate(strongBox = true) ?: generate(strongBox = false)!!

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

    @Synchronized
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

    @Synchronized
    override fun destroy() {
        try {
            keyStore.deleteEntry(alias)
        } catch (e: GeneralSecurityException) {
            // Nothing to delete.
        }
    }

    private companion object {
        const val PROVIDER = "AndroidKeyStore"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val FORMAT: Byte = 1
        const val IV_BYTES = 12
        const val TAG_BYTES = 16
        val AAD = "SimCompanion account session v1".toByteArray()
    }
}

/**
 * One file under the app's no-backup directory (Context.noBackupFilesDir: credential-encrypted storage, never in a cloud
 * backup or device transfer, removed with the app), replaced atomically.
 */
class NoBackupFile(dir: File, name: String) : SecretFile {
    private val file = AtomicFile(File(dir.apply { mkdirs() }, name))

    override fun read(): ByteArray? = try {
        file.readFully()
    } catch (e: FileNotFoundException) {
        null
    }

    override fun write(bytes: ByteArray) {
        val out = file.startWrite()
        try {
            out.write(bytes)
            file.finishWrite(out)
        } catch (e: IOException) {
            file.failWrite(out)
            throw e
        }
    }

    override fun delete() = file.delete()
}

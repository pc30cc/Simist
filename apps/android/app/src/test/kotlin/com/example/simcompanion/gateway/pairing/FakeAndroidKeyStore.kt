package com.example.simcompanion.gateway.pairing

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import com.example.simcompanion.protocol.TrustRecord
import com.example.simcompanion.protocol.TrustStore
import java.io.InputStream
import java.io.OutputStream
import java.security.Key
import java.security.KeyStoreSpi
import java.security.Provider
import java.security.SecureRandom
import java.security.Security
import java.security.cert.Certificate
import java.security.spec.AlgorithmParameterSpec
import java.util.Collections
import java.util.Date
import java.util.Enumeration
import java.util.concurrent.ConcurrentHashMap
import javax.crypto.KeyGeneratorSpi
import javax.crypto.SecretKey
import javax.crypto.spec.SecretKeySpec

/**
 * Host tests only: a stand-in for Android's `AndroidKeyStore` JCA provider, which Robolectric does not have, so that a
 * test can make the gateway's sealed stored trust (through the app's own [KeystoreSealer], unchanged) and so a real
 * [GatewayPairing]. Its AES keys are plain in-memory keys of this JVM: nothing about the phone's Keystore
 * (non-exportable keys, StrongBox, the TEE) is modelled or tested here, and [KeystoreSealer.securityLevel] reads
 * UNKNOWN. [install] before the test, [uninstall] after it (java.security.Security is shared by the JVM's tests).
 */
object FakeAndroidKeyStore {
    private const val NAME = "AndroidKeyStore"
    private val keys = ConcurrentHashMap<String, SecretKey>()

    fun install() {
        uninstall()
        Security.addProvider(TestProvider())
    }

    fun uninstall() {
        Security.removeProvider(NAME)
        keys.clear()
    }

    private class TestProvider : Provider(NAME, 1.0, "host tests only: in-memory keys, no Keystore") {
        init {
            putService(Factory(this, "KeyStore", NAME) { Store() })
            putService(Factory(this, "KeyGenerator", "AES") { Generator() })
        }
    }

    private class Factory(p: Provider, type: String, algorithm: String, private val make: () -> Any) :
        Provider.Service(p, type, algorithm, Factory::class.java.name, null, null) {
        override fun newInstance(constructorParameter: Any?): Any = make()
    }

    private class Store : KeyStoreSpi() {
        override fun engineLoad(stream: InputStream?, password: CharArray?) {}
        override fun engineGetKey(alias: String, password: CharArray?): Key? = keys[alias]
        override fun engineContainsAlias(alias: String): Boolean = keys.containsKey(alias)
        override fun engineDeleteEntry(alias: String) {
            keys.remove(alias)
        }
        override fun engineAliases(): Enumeration<String> = Collections.enumeration(keys.keys.toList())
        override fun engineSize(): Int = keys.size
        override fun engineIsKeyEntry(alias: String): Boolean = keys.containsKey(alias)
        override fun engineIsCertificateEntry(alias: String): Boolean = false
        override fun engineGetCertificateChain(alias: String): Array<Certificate>? = null
        override fun engineGetCertificate(alias: String): Certificate? = null
        override fun engineGetCreationDate(alias: String): Date? = null
        override fun engineGetCertificateAlias(cert: Certificate): String? = null
        override fun engineSetKeyEntry(alias: String, key: Key, password: CharArray?, chain: Array<out Certificate>?) =
            throw UnsupportedOperationException()
        override fun engineSetKeyEntry(alias: String, key: ByteArray, chain: Array<out Certificate>?) =
            throw UnsupportedOperationException()
        override fun engineSetCertificateEntry(alias: String, cert: Certificate) = throw UnsupportedOperationException()
        override fun engineStore(stream: OutputStream?, password: CharArray?) = throw UnsupportedOperationException()
    }

    /** Makes the AES key [KeystoreSealer] asks for and keeps it under the spec's alias, as the Keystore does. */
    private class Generator : KeyGeneratorSpi() {
        private var spec: KeyGenParameterSpec? = null

        override fun engineInit(params: AlgorithmParameterSpec?, random: SecureRandom?) {
            spec = params as KeyGenParameterSpec
        }
        override fun engineInit(random: SecureRandom?) = throw UnsupportedOperationException()
        override fun engineInit(keysize: Int, random: SecureRandom?) = throw UnsupportedOperationException()
        override fun engineGenerateKey(): SecretKey {
            val s = checkNotNull(spec)
            return SecretKeySpec(ByteArray(s.keySize / 8).also(SecureRandom()::nextBytes), "AES").also { keys[s.keystoreAlias] = it }
        }
    }
}

/**
 * Host tests only: stores a gateway trust record of synthetic bytes (no real key pair: nothing handshakes with it), with
 * the companion key [peer] (PAIRED) or none (UNPAIRED), where [GatewayPairing] reads it, sealed by [KeystoreSealer] over
 * [FakeAndroidKeyStore]. The secure-session library is not loaded on the JVM, so a GatewayPairing that found no stored
 * trust could not make its key; with this record it never tries.
 */
fun storeSyntheticGatewayTrust(context: Context, peer: ByteArray?) {
    TrustStore(FileBlobStore(context.noBackupFilesDir, "trust-v1.bin"), KeystoreSealer(), TrustRecord.Role.GATEWAY)
        .save(TrustRecord(TrustRecord.Role.GATEWAY, ByteArray(32) { 0x11 }, ByteArray(32) { 0x22 }, peer))
    check(GatewayPairing.hasStoredTrust(context)) { "the record is not where GatewayPairing reads it" }
}

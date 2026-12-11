package com.example.simcompanion.callaudio

import com.example.simcompanion.protocol.BlobStore
import com.example.simcompanion.protocol.RecordSealer

/** One blob in memory, as the app's no-backup file. */
class MemoryBlobStore(initial: ByteArray? = null) : BlobStore {
    private var bytes: ByteArray? = initial?.copyOf()
    override fun read(): ByteArray? = bytes?.copyOf()
    override fun write(bytes: ByteArray) {
        this.bytes = bytes.copyOf()
    }

    override fun delete() {
        bytes = null
    }
}

/**
 * Stands in for the Keystore sealer: a marker byte and an XOR, so a test can tell sealed from plain bytes, refuse
 * altered ones, and play a lost Keystore key ([broken]). Not cryptography.
 */
class XorSealer : RecordSealer {
    var broken = false
    var sealed = 0

    override fun seal(plaintext: ByteArray): ByteArray {
        sealed++
        return byteArrayOf(MARK) + plaintext.map { (it.toInt() xor 0x5A).toByte() }
    }

    override fun open(sealed: ByteArray): ByteArray? {
        if (broken || sealed.isEmpty() || sealed[0] != MARK) return null
        return sealed.copyOfRange(1, sealed.size).map { (it.toInt() xor 0x5A).toByte() }.toByteArray()
    }

    private companion object {
        const val MARK: Byte = 0x7E
    }
}

package com.example.simcompanion.protocol

/**
 * What a phone keeps across restarts (PAIRING.md section 8; ADR-0007 decision 9, PROPOSED): its own static key pair and,
 * once a pairing is confirmed, the peer's static public key. PSKs and scanned payloads are never part of it.
 *
 * Encoding, version 1: `version (1) || role (1) || flags (1) || local private (32) || local public (32)
 * [|| peer public (32)]`; flag bit 0 = a peer is pinned, other bits reserved (0). [decode] is fail-closed: any other
 * length, version, role or flag value, or an all-zero key, gives null, which the app treats as lost keys
 * (REPAIR_REQUIRED), never as "unpaired".
 *
 * The record holds a private key: the app stores it only sealed (Android: AES-GCM under a Keystore key, [TrustStore])
 * or in the Keychain (iOS), and never logs it; [toString] shows no key bytes.
 */
class TrustRecord(
    val role: Role,
    localPrivate: ByteArray,
    localPublic: ByteArray,
    peerPublic: ByteArray? = null,
) {
    enum class Role(val wire: Int) { GATEWAY(1), COMPANION(2) }

    private val priv = localPrivate.copyOf()
    private val pub = localPublic.copyOf()
    private val peer = peerPublic?.copyOf()

    init {
        require(priv.size == KEY_BYTES && pub.size == KEY_BYTES) { "keys must be $KEY_BYTES bytes" }
        require(peer == null || peer.size == KEY_BYTES) { "peer key must be $KEY_BYTES bytes" }
        require(!priv.allZero() && !pub.allZero() && peer?.allZero() != true) { "all-zero key" }
    }

    val localPrivate: ByteArray get() = priv.copyOf()
    val localPublic: ByteArray get() = pub.copyOf()
    val peerPublic: ByteArray? get() = peer?.copyOf()

    fun withPeer(peerPublic: ByteArray?) = TrustRecord(role, priv, pub, peerPublic)

    fun encode(): ByteArray {
        val out = ByteArray(HEADER_BYTES + 2 * KEY_BYTES + (if (peer != null) KEY_BYTES else 0))
        out[0] = VERSION.toByte()
        out[1] = role.wire.toByte()
        out[2] = (if (peer != null) FLAG_PEER else 0).toByte()
        priv.copyInto(out, HEADER_BYTES)
        pub.copyInto(out, HEADER_BYTES + KEY_BYTES)
        peer?.copyInto(out, HEADER_BYTES + 2 * KEY_BYTES)
        return out
    }

    /** Best effort: zeroes this object's copy of the private key. */
    fun erase() = priv.fill(0)

    override fun toString() = "TrustRecord(role=$role, peer=${peer != null})"

    companion object {
        const val VERSION = 1
        const val KEY_BYTES = 32
        const val HEADER_BYTES = 3
        const val FLAG_PEER = 1

        fun decode(bytes: ByteArray): TrustRecord? {
            if (bytes.size < HEADER_BYTES || bytes[0].toInt() != VERSION) return null
            val role = Role.entries.firstOrNull { it.wire == bytes[1].toInt() } ?: return null
            val flags = bytes[2].toInt() and 0xff
            if (flags and FLAG_PEER.inv() != 0) return null
            val hasPeer = flags == FLAG_PEER
            if (bytes.size != HEADER_BYTES + 2 * KEY_BYTES + (if (hasPeer) KEY_BYTES else 0)) return null
            fun key(i: Int) = bytes.copyOfRange(HEADER_BYTES + i * KEY_BYTES, HEADER_BYTES + (i + 1) * KEY_BYTES)
            val priv = key(0)
            val pub = key(1)
            val peer = if (hasPeer) key(2) else null
            if (priv.allZero() || pub.allZero() || peer?.allZero() == true) return null
            return TrustRecord(role, priv, pub, peer).also { priv.fill(0) }
        }

        private fun ByteArray.allZero() = all { it.toInt() == 0 }
    }
}

/** Seals and opens the stored record (Android: AES-256-GCM under a non-exportable Keystore key). */
interface RecordSealer {
    fun seal(plaintext: ByteArray): ByteArray

    /** Null when the record does not open (wrong key, altered bytes, key lost). */
    fun open(sealed: ByteArray): ByteArray?
}

/** One stored blob (Android: a file in no-backup app storage, replaced atomically). */
interface BlobStore {
    fun read(): ByteArray?
    fun write(bytes: ByteArray)
    fun delete()
}

/** The phone's stored trust, sealed by [sealer] in [blobs]. */
class TrustStore(private val blobs: BlobStore, private val sealer: RecordSealer, private val role: TrustRecord.Role) {
    sealed interface Loaded {
        /** Nothing stored: a fresh install, or after [clear]. */
        data object Absent : Loaded

        class Ok(val record: TrustRecord) : Loaded

        /** Something is stored but it does not open or decode, or belongs to the other role: REPAIR_REQUIRED. */
        data class Unreadable(val reason: String) : Loaded
    }

    fun load(): Loaded {
        val sealed = blobs.read() ?: return Loaded.Absent
        val plain = sealer.open(sealed) ?: return Loaded.Unreadable("stored trust does not open")
        try {
            val r = TrustRecord.decode(plain) ?: return Loaded.Unreadable("stored trust does not decode")
            if (r.role != role) return Loaded.Unreadable("stored trust is for the other role")
            return Loaded.Ok(r)
        } finally {
            plain.fill(0)
        }
    }

    fun save(record: TrustRecord) {
        require(record.role == role) { "record for the other role" }
        val plain = record.encode()
        try {
            blobs.write(sealer.seal(plain))
        } finally {
            plain.fill(0)
        }
    }

    /**
     * The stored private key for one handshake (DECISIONS D19 item 4: the app holds no private key between handshakes):
     * a new copy that the caller zeroes after use. Null when nothing readable of this role is stored or when the stored
     * public key is not [expectedPublic] (the record was replaced since the caller read it). The loaded record's own copy
     * is zeroed before this returns.
     */
    fun localPrivateKey(expectedPublic: ByteArray): ByteArray? {
        val r = (load() as? Loaded.Ok)?.record ?: return null
        try {
            return if (r.localPublic.contentEquals(expectedPublic)) r.localPrivate else null
        } finally {
            r.erase()
        }
    }

    /**
     * Stores [peerPublic] as the pinned peer (null: forgets it) in the stored record whose public key is [expectedPublic],
     * reading the private key only for this call (D19 item 4). False, and nothing written, when no such record is
     * readable.
     */
    fun updatePeer(expectedPublic: ByteArray, peerPublic: ByteArray?): Boolean {
        val r = (load() as? Loaded.Ok)?.record ?: return false
        val next = if (r.localPublic.contentEquals(expectedPublic)) r.withPeer(peerPublic) else null
        try {
            if (next == null) return false
            save(next)
            return true
        } finally {
            r.erase()
            next?.erase()
        }
    }

    fun clear() = blobs.delete()
}

package com.example.simcompanion.securesession

import com.example.simcompanion.protocol.ChannelKeyring
import com.example.simcompanion.protocol.NoiseHandshakeEngine

/*
 * The channel-only keyring of ADR-0008 (PROPOSED; LINK.md 5.3) over the generated UniFFI binding. Hand-written; the
 * binding is generated and packages/secure-session is unchanged: a channel handshake is the binding's existing KK
 * (`NoiseHandshake.reconnect`) with the channel prologue.
 */

/**
 * KK handshakes for L2CAP channels with this side's static key and the peer key pinned by the pairing.
 * [localPrivateKey] reads the static private key for one channel handshake (DECISIONS D19 item 4): a new copy, zeroed
 * here once the handshake object exists, so this keyring holds no private key between handshakes; null refuses the
 * handshake. (Our copy only: the copies inside the binding and `snow` are RA-001's.) [peerPublic] returns the current
 * pin (null: unpaired, no channel can be opened); pass the control keyring's own pin so an unpair takes effect at once,
 * e.g. `PinnedChannelKeyring(keySource) { keyring.pinnedPeer }`.
 */
class PinnedChannelKeyring(
    private val localPrivateKey: () -> ByteArray?,
    private val peerPublic: () -> ByteArray?,
) : ChannelKeyring {
    override fun newChannelHandshake(initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine? {
        val peer = peerPublic() ?: return null
        val h = withLocalKey(localPrivateKey) { k -> NoiseHandshake.reconnect(initiator, k, peer, prologue) } ?: return null
        return UniffiNoiseEngine(h)
    }
}

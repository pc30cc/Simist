package com.example.simcompanion.securesession

import com.example.simcompanion.protocol.ChannelKeyring
import com.example.simcompanion.protocol.NoiseHandshakeEngine

/*
 * The channel-only keyring of ADR-0008 (PROPOSED; LINK.md 5.3) over the generated UniFFI binding. Hand-written; the
 * binding is generated and packages/secure-session is unchanged: a channel handshake is the binding's existing KK
 * (`NoiseHandshake.reconnect`) with the channel prologue.
 */

/**
 * KK handshakes for L2CAP channels with this side's static key and the peer key pinned by the pairing. [peerPublic]
 * returns the current pin (null: unpaired, no channel can be opened); pass the keyring's own pin so an unpair takes
 * effect at once, e.g. `PinnedChannelKeyring(localPrivate) { keyring.pinnedPeer }`.
 */
class PinnedChannelKeyring(
    private val localPrivate: ByteArray,
    private val peerPublic: () -> ByteArray?,
) : ChannelKeyring {
    override fun newChannelHandshake(initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine? {
        val peer = peerPublic() ?: return null
        return UniffiNoiseEngine(NoiseHandshake.reconnect(initiator, localPrivate, peer, prologue))
    }
}

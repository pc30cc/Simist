package com.example.simcompanion.protocol

import com.example.simcompanion.protocol.v1.L2capReleaseReason

/*
 * L2CAP offers (LINK.md 5.3; ADR-0008 PROPOSED): the gateway's offer book and the companion's offer check.
 * Both take an injected monotonic clock in milliseconds; the book also takes the random source for offer ids.
 * Mirrors L2capOffers.swift and gen_stream_framing_vectors.py (OfferBook, OfferCheck).
 */

/** Expired at `openedAt + validForMs`; a clock reading before [start] (went backwards) counts as expired (fail closed). */
internal fun offerExpired(now: Long, start: Long, validForMs: Int): Boolean = now < start || now - start >= validForMs

private fun ByteArray.key(): String = joinToString("") { "%02x".format(it) }

/** Ids of offers that ended in this control session and how; the oldest is dropped beyond max_tracked_offers. */
private class EndedOffers {
    private val ids = LinkedHashMap<String, Ended>()

    enum class Ended { ALREADY_USED, EXPIRED }

    fun add(key: String, how: Ended) {
        ids.remove(key)
        ids[key] = how
        while (ids.size > L2capConstants.MAX_TRACKED_OFFERS) ids.remove(ids.keys.first())
    }

    operator fun get(key: String): Ended? = ids[key]
    operator fun contains(key: String): Boolean = key in ids
    fun clear() = ids.clear()
}

/** constants.json `l2cap.offer_open_refusals`, in order. */
enum class OfferOpenRefusal { NO_SESSION, UNKNOWN_PURPOSE, BAD_PSM, BAD_VALIDITY, PURPOSE_BUSY, ID_COLLISION }

/** constants.json `l2cap.bind_refusals`: each refusal and the `l2cap_release` reason the gateway sends for it. */
enum class BindRefusal(val releaseReason: L2capReleaseReason) {
    NO_SESSION(L2capReleaseReason.L2CAP_RELEASE_REASON_SESSION_ENDED),
    UNKNOWN_OFFER(L2capReleaseReason.L2CAP_RELEASE_REASON_BIND_REFUSED),
    ALREADY_USED(L2capReleaseReason.L2CAP_RELEASE_REASON_BIND_REFUSED),
    EXPIRED(L2capReleaseReason.L2CAP_RELEASE_REASON_EXPIRED),
    OFFER_MISMATCH(L2capReleaseReason.L2CAP_RELEASE_REASON_BIND_REFUSED),
    PURPOSE_MISMATCH(L2capReleaseReason.L2CAP_RELEASE_REASON_BIND_REFUSED),
}

/** An offer the gateway made: what `l2cap_offer` carries, plus when it was opened on the gateway's clock. */
class ChannelOffer(offerId: ByteArray, val psm: Int, val purpose: ChannelPurpose, val validForMs: Int, val openedAt: Long) {
    private val id = offerId.copyOf()
    val offerId: ByteArray get() = id.copyOf()
    val expiresAt: Long get() = openedAt + validForMs
}

sealed interface OfferOpenResult {
    class Opened(val offer: ChannelOffer) : OfferOpenResult
    data class Refused(val refusal: OfferOpenRefusal) : OfferOpenResult
}

sealed interface BindResult {
    class Bound(val offer: ChannelOffer) : BindResult
    data class Refused(val refusal: BindRefusal) : BindResult {
        val releaseReason: L2capReleaseReason get() = refusal.releaseReason
    }
}

/**
 * The gateway's offers for one control session at a time (LINK.md 5.3): at most one live offer or bound channel per
 * purpose, single use, expiring on [now] (monotonic, milliseconds), released, and all gone with the control session.
 * Thread-safe (the listener's worker thread and the link thread both use it).
 */
class L2capOfferBook(private val now: () -> Long, private val random: (Int) -> ByteArray) {
    private class Entry(val offer: ChannelOffer, var bound: Boolean = false)

    private var active = false
    private val offers = LinkedHashMap<String, Entry>()
    private val ended = EndedOffers()

    @Synchronized
    fun startSession() {
        active = true
        offers.clear()
        ended.clear()
    }

    /** Ends the control session: returns every open offer and bound channel (to close, reason SESSION_ENDED). */
    @Synchronized
    fun endSession(): List<ChannelOffer> {
        val all = offers.values.map { it.offer }
        active = false
        offers.clear()
        ended.clear()
        return all
    }

    @Synchronized
    fun open(purpose: Int, psm: Int, validForMs: Int): OfferOpenResult {
        if (!active) return OfferOpenResult.Refused(OfferOpenRefusal.NO_SESSION)
        val p = ChannelPurpose.fromWire(purpose) ?: return OfferOpenResult.Refused(OfferOpenRefusal.UNKNOWN_PURPOSE)
        if (psm !in CatalogueLimits.L2CAP_MIN_PSM..CatalogueLimits.L2CAP_MAX_PSM) {
            return OfferOpenResult.Refused(OfferOpenRefusal.BAD_PSM)
        }
        if (validForMs !in 1..CatalogueLimits.MAX_L2CAP_OFFER_VALID_MS) return OfferOpenResult.Refused(OfferOpenRefusal.BAD_VALIDITY)
        val t = now()
        val busy = offers.values.any {
            it.offer.purpose == p && (it.bound || !offerExpired(t, it.offer.openedAt, it.offer.validForMs))
        }
        if (busy) return OfferOpenResult.Refused(OfferOpenRefusal.PURPOSE_BUSY)
        repeat(3) {
            val id = random(L2capConstants.OFFER_ID_BYTES)
            check(id.size == L2capConstants.OFFER_ID_BYTES) { "random source returned ${id.size} bytes" }
            val k = id.key()
            if (k !in offers && k !in ended) {
                val offer = ChannelOffer(id, psm, p, validForMs, t)
                id.fill(0)
                offers[k] = Entry(offer)
                return OfferOpenResult.Opened(offer)
            }
        }
        return OfferOpenResult.Refused(OfferOpenRefusal.ID_COLLISION)
    }

    /**
     * The bind check for a channel accepted by the listener of [channelOfferId], whose `l2cap_bind` names [offerId] and
     * [purpose]. A check that reaches an open offer uses it up, whatever the outcome.
     */
    @Synchronized
    fun bind(channelOfferId: ByteArray, offerId: ByteArray, purpose: Int): BindResult {
        if (!active) return BindResult.Refused(BindRefusal.NO_SESSION)
        val k = channelOfferId.key()
        ended[k]?.let {
            return BindResult.Refused(if (it == EndedOffers.Ended.EXPIRED) BindRefusal.EXPIRED else BindRefusal.ALREADY_USED)
        }
        val e = offers[k] ?: return BindResult.Refused(BindRefusal.UNKNOWN_OFFER)
        if (e.bound) return BindResult.Refused(BindRefusal.ALREADY_USED)
        if (offerExpired(now(), e.offer.openedAt, e.offer.validForMs)) {
            offers.remove(k)
            ended.add(k, EndedOffers.Ended.EXPIRED)
            return BindResult.Refused(BindRefusal.EXPIRED)
        }
        val refusal = when {
            !offerId.contentEquals(channelOfferId) -> BindRefusal.OFFER_MISMATCH
            purpose != e.offer.purpose.wire -> BindRefusal.PURPOSE_MISMATCH
            else -> null
        }
        if (refusal != null) {
            offers.remove(k)
            ended.add(k, EndedOffers.Ended.ALREADY_USED)
            return BindResult.Refused(refusal)
        }
        e.bound = true
        return BindResult.Bound(e.offer)
    }

    /** Ends an open offer or a bound channel; false if [offerId] names neither. */
    @Synchronized
    fun release(offerId: ByteArray): Boolean {
        val k = offerId.key()
        if (offers.remove(k) == null) return false
        ended.add(k, EndedOffers.Ended.ALREADY_USED)
        return true
    }

    /** A bound channel exists: "in use" for the control session's SessionRenewalPolicy (LINK.md 5.3). */
    @Synchronized
    fun inUse(): Boolean = offers.values.any { it.bound }

    /** Removes and returns the open offers that have expired (their listeners must close). */
    @Synchronized
    fun expire(): List<ChannelOffer> {
        val t = now()
        val gone = offers.filter { (_, e) -> !e.bound && offerExpired(t, e.offer.openedAt, e.offer.validForMs) }
        for (k in gone.keys) {
            offers.remove(k)
            ended.add(k, EndedOffers.Ended.EXPIRED)
        }
        return gone.values.map { it.offer }
    }

    /** The earliest expiry of an open offer, for a timer tied to the offers (null: none open). */
    @Synchronized
    fun nextExpiry(): Long? = offers.values.filter { !it.bound }.minOfOrNull { it.offer.expiresAt }
}

/** constants.json `l2cap.offer_check_rejections`, in order. */
enum class OfferCheckRejection { NO_SESSION, BAD_OFFER_ID, BAD_PSM, UNKNOWN_PURPOSE, BAD_VALIDITY, DUPLICATE_OFFER, TOO_MANY_OFFERS }

/** constants.json `l2cap.offer_take_refusals`, in order. */
enum class OfferTakeRefusal { NO_SESSION, UNKNOWN_OFFER, ALREADY_USED, EXPIRED }

/** An offer the companion accepted: usable until [deadline] on the companion's own clock. */
class ReceivedOffer(offerId: ByteArray, val psm: Int, val purpose: ChannelPurpose, val validForMs: Int, val receivedAt: Long) {
    private val id = offerId.copyOf()
    val offerId: ByteArray get() = id.copyOf()
    val deadline: Long get() = receivedAt + validForMs
}

sealed interface OfferCheckResult {
    class Accepted(val offer: ReceivedOffer) : OfferCheckResult
    data class Rejected(val rejection: OfferCheckRejection) : OfferCheckResult
}

sealed interface OfferTakeResult {
    class Taken(val offer: ReceivedOffer) : OfferTakeResult
    data class Refused(val refusal: OfferTakeRefusal) : OfferTakeResult
}

/**
 * The companion's check of received `l2cap_offer`s for one control session (LINK.md 5.3): PSM range, known purpose,
 * validity within the limit, ids never seen in this session, expiry by its own monotonic clock [now]. Thread-safe.
 */
class L2capOfferCheck(private val now: () -> Long) {
    private var active = false
    private val pending = LinkedHashMap<String, ReceivedOffer>()
    private val taken = HashSet<String>() // channels opened from a taken offer, until released
    private val ended = EndedOffers()

    @Synchronized
    fun startSession() {
        active = true
        pending.clear()
        taken.clear()
        ended.clear()
    }

    @Synchronized
    fun endSession() {
        active = false
        pending.clear()
        taken.clear()
        ended.clear()
    }

    /** A channel from a taken offer is open: "in use" for the SessionRenewalPolicy (LINK.md 5.3). */
    @Synchronized
    fun inUse(): Boolean = taken.isNotEmpty()

    @Synchronized
    fun receive(offerId: ByteArray, psm: Int, purpose: Int, validForMs: Int): OfferCheckResult {
        fun reject(r: OfferCheckRejection) = OfferCheckResult.Rejected(r)
        if (!active) return reject(OfferCheckRejection.NO_SESSION)
        if (offerId.size != L2capConstants.OFFER_ID_BYTES) return reject(OfferCheckRejection.BAD_OFFER_ID)
        if (psm !in CatalogueLimits.L2CAP_MIN_PSM..CatalogueLimits.L2CAP_MAX_PSM) return reject(OfferCheckRejection.BAD_PSM)
        val p = ChannelPurpose.fromWire(purpose) ?: return reject(OfferCheckRejection.UNKNOWN_PURPOSE)
        if (validForMs !in 1..CatalogueLimits.MAX_L2CAP_OFFER_VALID_MS) return reject(OfferCheckRejection.BAD_VALIDITY)
        val k = offerId.key()
        if (k in pending || k in ended) return reject(OfferCheckRejection.DUPLICATE_OFFER)
        if (pending.size >= L2capConstants.MAX_TRACKED_OFFERS) return reject(OfferCheckRejection.TOO_MANY_OFFERS)
        val o = ReceivedOffer(offerId, psm, p, validForMs, now())
        pending[k] = o
        return OfferCheckResult.Accepted(o)
    }

    /** Hands out a pending offer once, if it has not expired on this side's clock. */
    @Synchronized
    fun take(offerId: ByteArray): OfferTakeResult {
        if (!active) return OfferTakeResult.Refused(OfferTakeRefusal.NO_SESSION)
        val k = offerId.key()
        ended[k]?.let {
            return OfferTakeResult.Refused(if (it == EndedOffers.Ended.EXPIRED) OfferTakeRefusal.EXPIRED else OfferTakeRefusal.ALREADY_USED)
        }
        val o = pending.remove(k) ?: return OfferTakeResult.Refused(OfferTakeRefusal.UNKNOWN_OFFER)
        if (offerExpired(now(), o.receivedAt, o.validForMs)) {
            ended.add(k, EndedOffers.Ended.EXPIRED)
            return OfferTakeResult.Refused(OfferTakeRefusal.EXPIRED)
        }
        ended.add(k, EndedOffers.Ended.ALREADY_USED)
        taken += k
        return OfferTakeResult.Taken(o)
    }

    /** The offer or its channel ended (`l2cap_release` either way, or the channel closed). */
    @Synchronized
    fun release(offerId: ByteArray): Boolean {
        val k = offerId.key()
        if (taken.remove(k)) return true
        if (pending.remove(k) == null) return false
        ended.add(k, EndedOffers.Ended.ALREADY_USED)
        return true
    }
}

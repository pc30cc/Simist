import Foundation

// L2CAP offers (LINK.md 5.3; ADR-0008 PROPOSED): the gateway's offer book and the companion's offer check.
// Both take an injected monotonic clock in milliseconds; the book also takes the random source for offer ids.
// Mirrors L2capOffers.kt and gen_stream_framing_vectors.py (OfferBook, OfferCheck).

/// Expired at `start + validForMs`; a clock reading before `start` (went backwards) counts as expired (fail closed).
func offerExpired(now: Int64, start: Int64, validForMs: Int) -> Bool {
    now < start || now - start >= Int64(validForMs)
}

private enum Ended { case alreadyUsed, expired }

/// Ids of offers that ended in this control session and how; the oldest is dropped beyond max_tracked_offers.
private struct EndedOffers {
    private var order: [[UInt8]] = []
    private var how: [[UInt8]: Ended] = [:]

    mutating func add(_ id: [UInt8], _ h: Ended) {
        if how[id] != nil { order.removeAll { $0 == id } }
        order.append(id)
        how[id] = h
        while order.count > L2capConstants.maxTrackedOffers { how[order.removeFirst()] = nil }
    }

    subscript(_ id: [UInt8]) -> Ended? { how[id] }

    mutating func clear() {
        order.removeAll()
        how.removeAll()
    }
}

/// constants.json `l2cap.offer_open_refusals`, in order.
public enum OfferOpenRefusal: String, CaseIterable, Error, Sendable {
    case noSession = "NO_SESSION"
    case unknownPurpose = "UNKNOWN_PURPOSE"
    case badPsm = "BAD_PSM"
    case badValidity = "BAD_VALIDITY"
    case purposeBusy = "PURPOSE_BUSY"
    case idCollision = "ID_COLLISION"
}

/// constants.json `l2cap.bind_refusals`: each refusal and the `l2cap_release` reason the gateway sends for it.
public enum BindRefusal: String, CaseIterable, Error, Sendable {
    case noSession = "NO_SESSION"
    case unknownOffer = "UNKNOWN_OFFER"
    case alreadyUsed = "ALREADY_USED"
    case expired = "EXPIRED"
    case offerMismatch = "OFFER_MISMATCH"
    case purposeMismatch = "PURPOSE_MISMATCH"

    public var releaseReason: SCv1_L2capReleaseReason {
        switch self {
        case .noSession: return .sessionEnded
        case .expired: return .expired
        case .unknownOffer, .alreadyUsed, .offerMismatch, .purposeMismatch: return .bindRefused
        }
    }
}

/// An offer the gateway made: what `l2cap_offer` carries, plus when it was opened on the gateway's clock.
public struct ChannelOffer: Sendable {
    public let offerId: [UInt8]
    public let psm: Int
    public let purpose: ChannelPurpose
    public let validForMs: Int
    public let openedAt: Int64
    public var expiresAt: Int64 { openedAt + Int64(validForMs) }
}

/// The gateway's offers for one control session at a time (LINK.md 5.3): at most one live offer or bound channel per
/// purpose, single use, expiring on `now` (monotonic, milliseconds), released, and all gone with the control session.
/// Thread-safe.
public final class L2capOfferBook: @unchecked Sendable {
    private struct Entry {
        let offer: ChannelOffer
        var bound = false
    }

    private let now: () -> Int64
    private let random: (Int) -> [UInt8]
    private let lock = NSLock()
    private var active = false
    private var order: [[UInt8]] = []
    private var offers: [[UInt8]: Entry] = [:]
    private var ended = EndedOffers()

    public init(now: @escaping () -> Int64, random: @escaping (Int) -> [UInt8]) {
        self.now = now
        self.random = random
    }

    public func startSession() {
        lock.withLock {
            active = true
            order.removeAll()
            offers.removeAll()
            ended.clear()
        }
    }

    /// Ends the control session: returns every open offer and bound channel (to close, reason SESSION_ENDED).
    public func endSession() -> [ChannelOffer] {
        lock.withLock {
            let all = order.compactMap { offers[$0]?.offer }
            active = false
            order.removeAll()
            offers.removeAll()
            ended.clear()
            return all
        }
    }

    public func open(purpose: Int, psm: Int, validForMs: Int) -> Result<ChannelOffer, OfferOpenRefusal> {
        lock.withLock {
            guard active else { return .failure(.noSession) }
            guard (0...255).contains(purpose), let p = ChannelPurpose(rawValue: UInt8(purpose)) else {
                return .failure(.unknownPurpose)
            }
            guard (CatalogueLimits.l2capMinPsm...CatalogueLimits.l2capMaxPsm).contains(psm) else { return .failure(.badPsm) }
            guard (1...CatalogueLimits.maxL2capOfferValidMs).contains(validForMs) else { return .failure(.badValidity) }
            let t = now()
            let busy = offers.values.contains {
                $0.offer.purpose == p && ($0.bound || !offerExpired(now: t, start: $0.offer.openedAt, validForMs: $0.offer.validForMs))
            }
            if busy { return .failure(.purposeBusy) }
            for _ in 0..<3 {
                let id = random(L2capConstants.offerIdBytes)
                precondition(id.count == L2capConstants.offerIdBytes, "random source returned \(id.count) bytes")
                if offers[id] == nil && ended[id] == nil {
                    let offer = ChannelOffer(offerId: id, psm: psm, purpose: p, validForMs: validForMs, openedAt: t)
                    offers[id] = Entry(offer: offer)
                    order.append(id)
                    return .success(offer)
                }
            }
            return .failure(.idCollision)
        }
    }

    /// The bind check for a channel accepted by the listener of `channelOfferId`, whose `l2cap_bind` names `offerId`
    /// and `purpose`. A check that reaches an open offer uses it up, whatever the outcome.
    public func bind(channelOfferId: [UInt8], offerId: [UInt8], purpose: Int) -> Result<ChannelOffer, BindRefusal> {
        lock.withLock {
            guard active else { return .failure(.noSession) }
            let k = channelOfferId
            if let h = ended[k] { return .failure(h == .expired ? .expired : .alreadyUsed) }
            guard let e = offers[k] else { return .failure(.unknownOffer) }
            if e.bound { return .failure(.alreadyUsed) }
            if offerExpired(now: now(), start: e.offer.openedAt, validForMs: e.offer.validForMs) {
                remove(k, .expired)
                return .failure(.expired)
            }
            var refusal: BindRefusal? = nil
            if offerId != channelOfferId {
                refusal = .offerMismatch
            } else if purpose != Int(e.offer.purpose.rawValue) {
                refusal = .purposeMismatch
            }
            if let refusal {
                remove(k, .alreadyUsed)
                return .failure(refusal)
            }
            offers[k]!.bound = true
            return .success(e.offer)
        }
    }

    /// Ends an open offer or a bound channel; false if `offerId` names neither.
    @discardableResult
    public func release(offerId: [UInt8]) -> Bool {
        lock.withLock {
            guard offers[offerId] != nil else { return false }
            remove(offerId, .alreadyUsed)
            return true
        }
    }

    /// A bound channel exists: "in use" for the control session's SessionRenewalPolicy (LINK.md 5.3).
    public func inUse() -> Bool { lock.withLock { offers.values.contains { $0.bound } } }

    /// Removes and returns the open offers that have expired (their listeners must close).
    public func expire() -> [ChannelOffer] {
        lock.withLock {
            let t = now()
            let gone = order.compactMap { offers[$0] }.filter {
                !$0.bound && offerExpired(now: t, start: $0.offer.openedAt, validForMs: $0.offer.validForMs)
            }.map(\.offer)
            for o in gone { remove(o.offerId, .expired) }
            return gone
        }
    }

    /// The earliest expiry of an open offer, for a timer tied to the offers (nil: none open).
    public func nextExpiry() -> Int64? {
        lock.withLock { offers.values.filter { !$0.bound }.map(\.offer.expiresAt).min() }
    }

    private func remove(_ k: [UInt8], _ how: Ended) {
        offers[k] = nil
        order.removeAll { $0 == k }
        ended.add(k, how)
    }
}

/// constants.json `l2cap.offer_check_rejections`, in order.
public enum OfferCheckRejection: String, CaseIterable, Error, Sendable {
    case noSession = "NO_SESSION"
    case badOfferId = "BAD_OFFER_ID"
    case badPsm = "BAD_PSM"
    case unknownPurpose = "UNKNOWN_PURPOSE"
    case badValidity = "BAD_VALIDITY"
    case duplicateOffer = "DUPLICATE_OFFER"
    case tooManyOffers = "TOO_MANY_OFFERS"
}

/// constants.json `l2cap.offer_take_refusals`, in order.
public enum OfferTakeRefusal: String, CaseIterable, Error, Sendable {
    case noSession = "NO_SESSION"
    case unknownOffer = "UNKNOWN_OFFER"
    case alreadyUsed = "ALREADY_USED"
    case expired = "EXPIRED"
}

/// An offer the companion accepted: usable until `deadline` on the companion's own clock.
public struct ReceivedOffer: Sendable {
    public let offerId: [UInt8]
    public let psm: Int
    public let purpose: ChannelPurpose
    public let validForMs: Int
    public let receivedAt: Int64
    public var deadline: Int64 { receivedAt + Int64(validForMs) }
}

/// The companion's check of received `l2cap_offer`s for one control session (LINK.md 5.3): PSM range, known purpose,
/// validity within the limit, ids never seen in this session, expiry by its own monotonic clock `now`. Thread-safe.
public final class L2capOfferCheck: @unchecked Sendable {
    private let now: () -> Int64
    private let lock = NSLock()
    private var active = false
    private var pending: [[UInt8]: ReceivedOffer] = [:]
    private var taken: Set<[UInt8]> = []   // channels opened from a taken offer, until released
    private var ended = EndedOffers()

    public init(now: @escaping () -> Int64) { self.now = now }

    public func startSession() {
        lock.withLock {
            active = true
            pending.removeAll()
            taken.removeAll()
            ended.clear()
        }
    }

    public func endSession() {
        lock.withLock {
            active = false
            pending.removeAll()
            taken.removeAll()
            ended.clear()
        }
    }

    /// A channel from a taken offer is open: "in use" for the SessionRenewalPolicy (LINK.md 5.3).
    public func inUse() -> Bool { lock.withLock { !taken.isEmpty } }

    public func receive(offerId: [UInt8], psm: Int, purpose: Int, validForMs: Int) -> Result<ReceivedOffer, OfferCheckRejection> {
        lock.withLock {
            guard active else { return .failure(.noSession) }
            guard offerId.count == L2capConstants.offerIdBytes else { return .failure(.badOfferId) }
            guard (CatalogueLimits.l2capMinPsm...CatalogueLimits.l2capMaxPsm).contains(psm) else { return .failure(.badPsm) }
            guard (0...255).contains(purpose), let p = ChannelPurpose(rawValue: UInt8(purpose)) else {
                return .failure(.unknownPurpose)
            }
            guard (1...CatalogueLimits.maxL2capOfferValidMs).contains(validForMs) else { return .failure(.badValidity) }
            if pending[offerId] != nil || ended[offerId] != nil { return .failure(.duplicateOffer) }
            if pending.count >= L2capConstants.maxTrackedOffers { return .failure(.tooManyOffers) }
            let o = ReceivedOffer(offerId: offerId, psm: psm, purpose: p, validForMs: validForMs, receivedAt: now())
            pending[offerId] = o
            return .success(o)
        }
    }

    /// Hands out a pending offer once, if it has not expired on this side's clock.
    public func take(offerId: [UInt8]) -> Result<ReceivedOffer, OfferTakeRefusal> {
        lock.withLock {
            guard active else { return .failure(.noSession) }
            if let h = ended[offerId] { return .failure(h == .expired ? .expired : .alreadyUsed) }
            guard let o = pending.removeValue(forKey: offerId) else { return .failure(.unknownOffer) }
            if offerExpired(now: now(), start: o.receivedAt, validForMs: o.validForMs) {
                ended.add(offerId, .expired)
                return .failure(.expired)
            }
            ended.add(offerId, .alreadyUsed)
            taken.insert(offerId)
            return .success(o)
        }
    }

    /// The offer or its channel ended (`l2cap_release` either way, or the channel closed).
    @discardableResult
    public func release(offerId: [UInt8]) -> Bool {
        lock.withLock {
            if taken.remove(offerId) != nil { return true }
            guard pending.removeValue(forKey: offerId) != nil else { return false }
            ended.add(offerId, .alreadyUsed)
            return true
        }
    }
}

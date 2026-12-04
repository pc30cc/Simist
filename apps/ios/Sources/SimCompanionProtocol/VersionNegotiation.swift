// NV1 Hello / version negotiation (packages/protocol/NEGOTIATION.md).
// A pure function of the local offer and the peer's offer: both phones compute the same result
// from the same two Hello messages. Protocol numbers are unsigned 32-bit values (UInt32).

/// The negotiation part of a Hello.
public struct NegotiationOffer: Equatable, Sendable {
    public static let roleAndroidGateway = 1
    public static let roleIOSCompanion = 2

    /// Wire value of `PeerRole`: 1 = Android gateway, 2 = iOS companion.
    public var role: Int
    public var minProtocolMajor: UInt32
    public var maxProtocolMajor: UInt32
    /// Highest minor implemented of `maxProtocolMajor`.
    public var maxProtocolMinor: UInt32
    /// Largest record this side is willing to receive.
    public var maxRecordBytes: UInt32

    public init(role: Int, minProtocolMajor: UInt32, maxProtocolMajor: UInt32,
                maxProtocolMinor: UInt32, maxRecordBytes: UInt32) {
        self.role = role
        self.minProtocolMajor = minProtocolMajor
        self.maxProtocolMajor = maxProtocolMajor
        self.maxProtocolMinor = maxProtocolMinor
        self.maxRecordBytes = maxRecordBytes
    }

    /// The offer of this build (constants.json → protocol).
    public static func currentBuild(role: Int, maxRecordBytes: Int = ProtocolLimits.maxRecordBytes) -> NegotiationOffer {
        NegotiationOffer(role: role,
                         minProtocolMajor: UInt32(ProtocolVersion.minSupportedMajor),
                         maxProtocolMajor: UInt32(ProtocolVersion.major),
                         maxProtocolMinor: UInt32(ProtocolVersion.minor),
                         maxRecordBytes: UInt32(maxRecordBytes))
    }

    /// The negotiation part of a received Hello. `app_version` never affects the outcome.
    public init(hello: SCv1_Hello) {
        self.init(role: hello.role.rawValue,
                  minProtocolMajor: hello.minProtocolMajor,
                  maxProtocolMajor: hello.maxProtocolMajor,
                  maxProtocolMinor: hello.maxProtocolMinor,
                  maxRecordBytes: hello.maxRecordBytes)
    }
}

/// Order and names mirror constants.json → negotiation_rejections.
public enum NegotiationRejection: String, CaseIterable, Sendable {
    case invalidLocalOffer = "INVALID_LOCAL_OFFER"
    case invalidPeerOffer = "INVALID_PEER_OFFER"
    case roleConflict = "ROLE_CONFLICT"
    /// The peer's app must be updated.
    case peerTooOld = "PEER_TOO_OLD"
    /// This app must be updated.
    case localTooOld = "LOCAL_TOO_OLD"
}

public enum NegotiationOutcome: Equatable, Sendable {
    /// `sendMaxRecordBytes` is the peer's receive limit; `receiveMaxRecordBytes` is this side's.
    case agreed(major: UInt32, minor: UInt32, sendMaxRecordBytes: UInt32, receiveMaxRecordBytes: UInt32)
    case rejected(NegotiationRejection)
}

public enum VersionNegotiation {
    private static let recordBounds =
        UInt32(ProtocolLimits.minPeerMaxRecordBytes)...UInt32(ProtocolLimits.maxRecordBytes)

    private static func isValid(_ o: NegotiationOffer) -> Bool {
        (o.role == NegotiationOffer.roleAndroidGateway || o.role == NegotiationOffer.roleIOSCompanion)
            && o.minProtocolMajor >= 1 && o.minProtocolMajor <= o.maxProtocolMajor
            && recordBounds.contains(o.maxRecordBytes)
    }

    /// NEGOTIATION.md §4; the steps are applied in order.
    public static func negotiate(local: NegotiationOffer, peer: NegotiationOffer) -> NegotiationOutcome {
        if !isValid(local) { return .rejected(.invalidLocalOffer) }
        if !isValid(peer) { return .rejected(.invalidPeerOffer) }
        if local.role == peer.role { return .rejected(.roleConflict) }
        let lo = max(local.minProtocolMajor, peer.minProtocolMajor)
        let hi = min(local.maxProtocolMajor, peer.maxProtocolMajor)
        if lo > hi {
            return .rejected(peer.maxProtocolMajor < local.minProtocolMajor ? .peerTooOld : .localTooOld)
        }
        // C1: a side whose highest major is above `hi` implements every minor of `hi`.
        let minor = [local, peer].filter { $0.maxProtocolMajor == hi }.map(\.maxProtocolMinor).min()!
        return .agreed(major: hi, minor: minor,
                       sendMaxRecordBytes: peer.maxRecordBytes,
                       receiveMaxRecordBytes: local.maxRecordBytes)
    }
}

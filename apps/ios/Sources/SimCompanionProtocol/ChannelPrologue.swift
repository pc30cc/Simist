// The Noise prologue of an L2CAP channel session (LINK.md 5.3; ADR-0008 PROPOSED):
//   "SimCompanion LK1 Noise v0" || 0x03 || "L2" || control_session_id (16) || offer_id (16) || purpose (1)
// Mirrors ChannelPrologue.kt and gen_stream_framing_vectors.py.

/// A channel's purpose (constants.json `l2cap.purposes` = proto `L2capPurpose`) and the LF1 channel of its records.
public enum ChannelPurpose: UInt8, CaseIterable, Sendable {
    case bulk = 1
    case media = 2

    public var channel: LinkFraming.Channel { self == .bulk ? .bulk : .media }
    public var name: String { self == .bulk ? "bulk" : "media" }
}

/// constants.json `l2cap.prologue_rejections`, in order.
public enum ChannelPrologueError: String, CaseIterable, Error, Sendable {
    case badSessionId = "BAD_SESSION_ID"
    case badOfferId = "BAD_OFFER_ID"
    case unknownPurpose = "UNKNOWN_PURPOSE"
}

public enum ChannelPrologue {
    /// The 61-byte prologue, or the first rule it breaks (lengths, then purpose).
    public static func build(controlSessionId: [UInt8], offerId: [UInt8], purpose: Int) -> Result<[UInt8], ChannelPrologueError> {
        guard controlSessionId.count == ProtocolLimits.sessionIdBytes else { return .failure(.badSessionId) }
        guard offerId.count == L2capConstants.offerIdBytes else { return .failure(.badOfferId) }
        guard (0...255).contains(purpose), ChannelPurpose(rawValue: UInt8(purpose)) != nil else {
            return .failure(.unknownPurpose)
        }
        let p = NoiseLinkAuthenticator.prologueBase + [L2capConstants.channelMode] + Array(L2capConstants.bindingMarker.utf8)
            + controlSessionId + offerId + [UInt8(purpose)]
        precondition(p.count == L2capConstants.prologueBytes)
        return .success(p)
    }
}

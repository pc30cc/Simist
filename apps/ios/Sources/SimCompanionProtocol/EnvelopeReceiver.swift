import Foundation
import SwiftProtobuf

/// EV1 rejection reasons, in check order (packages/protocol/ENVELOPE.md §3; constants.json).
public enum EnvelopeRejection: String, CaseIterable, Sendable {
    case failed = "FAILED"
    case payloadTooLarge = "PAYLOAD_TOO_LARGE"
    case malformedEncoding = "MALFORMED_ENCODING"
    case protocolMajorUnsupported = "PROTOCOL_MAJOR_UNSUPPORTED"
    case badMessageID = "BAD_MESSAGE_ID"
    case badCorrelationID = "BAD_CORRELATION_ID"
    case sessionMismatch = "SESSION_MISMATCH"
    case badDirection = "BAD_DIRECTION"
    case badChannel = "BAD_CHANNEL"
    case sequenceReplay = "SEQUENCE_REPLAY"
    case badOperationID = "BAD_OPERATION_ID"
    case missingBody = "MISSING_BODY"
    case bodyNotAllowed = "BODY_NOT_ALLOWED"
    case invalidBody = "INVALID_BODY"
}

public enum EnvelopeVerdict: Equatable, Sendable {
    case accepted(SCv1_Envelope)
    /// Binding checks passed; the body is unusable. The session stays open.
    case rejectedMessage(reason: EnvelopeRejection, field: String, messageID: Data)
    /// The receiver is now failed; the session owner must close the session.
    case rejectedFatal(EnvelopeRejection)
}

/// EV1 (revision 2) envelope receiver for one authenticated session (ENVELOPE.md).
/// Decisions are taken on parsed values only; this type never re-serializes a message.
///
/// Input must be the authenticated plaintext of one secure record (WP-B02); this type never
/// authenticates anything itself. Value type: the session's single owner mutates it.
/// Fail-closed: after a fatal rejection every later call returns `.failed`.
public struct EnvelopeReceiver: Sendable {
    public enum State: Sendable { case open, failed }
    public enum ConfigurationError: Error { case badSessionID, badLocalRole }

    public private(set) var state: State = .open
    public private(set) var lastSequence: UInt64

    private let sessionID: Data
    private let inboundDirection: SCv1_Direction
    private let senderRole: SCv1_PeerRole

    public init(localRole: SCv1_PeerRole, sessionID: [UInt8], initialLastSequence: UInt64 = 0) throws {
        guard sessionID.count == ProtocolLimits.sessionIdBytes else { throw ConfigurationError.badSessionID }
        switch localRole {
        case .iosCompanion:
            inboundDirection = .gatewayToCompanion
            senderRole = .androidGateway
        case .androidGateway:
            inboundDirection = .companionToGateway
            senderRole = .iosCompanion
        default:
            throw ConfigurationError.badLocalRole
        }
        self.sessionID = Data(sessionID)
        self.lastSequence = initialLastSequence
    }

    /// - Parameter arrivalChannel: the LF1 channel byte the record arrived on.
    public mutating func accept(arrivalChannel: Int, payload: [UInt8]) -> EnvelopeVerdict {
        if state == .failed { return .rejectedFatal(.failed) }
        if payload.count > ProtocolLimits.maxLogicalPayloadBytes { return fatal(.payloadTooLarge) }
        let e: SCv1_Envelope
        do {
            e = try SCv1_Envelope(serializedBytes: payload)
        } catch {
            return fatal(.malformedEncoding)
        }
        if e.protocolMajor != UInt32(ProtocolVersion.major) { return fatal(.protocolMajorUnsupported) }
        if e.messageID.count != ProtocolLimits.messageIdBytes { return fatal(.badMessageID) }
        if !Self.emptyOr(e.correlationID, ProtocolLimits.messageIdBytes) { return fatal(.badCorrelationID) }
        if e.sessionID != sessionID { return fatal(.sessionMismatch) }
        if e.direction.rawValue != inboundDirection.rawValue { return fatal(.badDirection) }
        if !Self.known(e.channel) || e.channel.rawValue != arrivalChannel { return fatal(.badChannel) }
        if e.sequence == 0 || e.sequence <= lastSequence { return fatal(.sequenceReplay) }
        if !Self.emptyOr(e.operationID, ProtocolLimits.operationIdBytes) { return fatal(.badOperationID) }

        lastSequence = e.sequence
        guard let body = e.body else { return .rejectedMessage(reason: .missingBody, field: "", messageID: e.messageID) }
        let catalogue = CatalogueValidator.name(body)
        var allowed: Bool
        if let catalogue {
            allowed = CatalogueValidator.admitted(catalogue, e)  // MESSAGES.md §2
        } else {
            allowed = e.channel == .control
            if case .deviceStatus = body, e.direction != .gatewayToCompanion { allowed = false }
        }
        if !allowed { return .rejectedMessage(reason: .bodyNotAllowed, field: "", messageID: e.messageID) }
        let violation = catalogue.map { CatalogueValidator.violation($0, body, e) } ?? bodyViolation(body, e)
        if let field = violation {
            return .rejectedMessage(reason: .invalidBody, field: field, messageID: e.messageID)
        }
        return .accepted(e)
    }

    private mutating func fatal(_ reason: EnvelopeRejection) -> EnvelopeVerdict {
        state = .failed
        return .rejectedFatal(reason)
    }

    /// First violated rule of ENVELOPE.md §5, or nil.
    private func bodyViolation(_ body: SCv1_Envelope.OneOf_Body, _ e: SCv1_Envelope) -> String? {
        switch body {
        case .hello(let h):
            if h.role.rawValue != senderRole.rawValue { return "hello.role" }
            if h.minProtocolMajor < 1 || h.minProtocolMajor > h.maxProtocolMajor { return "hello.min_protocol_major" }
            if !Self.boundedText(h.appVersion, 1, ProtocolLimits.maxAppVersionChars) { return "hello.app_version" }
            let records = UInt32(ProtocolLimits.minPeerMaxRecordBytes)...UInt32(ProtocolLimits.maxRecordBytes)
            if !records.contains(h.maxRecordBytes) { return "hello.max_record_bytes" }
            return nil
        case .capabilities(let c):
            if c.reports.count > ProtocolLimits.maxCapabilityReports { return "capabilities.reports" }
            var seen = Set<Int>()
            for r in c.reports {
                // Unknown non-zero ids/states are accepted (ENVELOPE.md §6); the handler ignores/downgrades them.
                if r.id.rawValue == 0 || !seen.insert(r.id.rawValue).inserted { return "capabilities.reports.id" }
                if r.state.rawValue == 0 { return "capabilities.reports.state" }
                if r.missingPrerequisites.count > ProtocolLimits.maxCapabilityPrerequisites
                    || !r.missingPrerequisites.allSatisfy({
                        Self.keyed($0, 1, ProtocolLimits.maxPrerequisiteKeyChars, Self.isPrerequisiteKeyScalar)
                    }) {
                    return "capabilities.reports.missing_prerequisites"
                }
            }
            return nil
        case .close(let c):
            return c.reason.rawValue == 0 ? "close.reason" : nil
        case .ping(let p):
            return Self.nonceOK(p.nonce) ? nil : "ping.nonce"
        case .pong(let p):
            if !Self.nonceOK(p.nonce) { return "pong.nonce" }
            if e.correlationID.isEmpty { return "pong.correlation_id" }
            return nil
        case .error(let r):
            if r.code.rawValue == 0 { return "error.code" }
            if r.category.rawValue == 0 { return "error.category" }
            if !Self.emptyOr(r.operationID, ProtocolLimits.operationIdBytes) { return "error.operation_id" }
            if !Self.keyed(r.safeUserMessageKey, 1, ProtocolLimits.maxUserMessageKeyChars, Self.isUserMessageKeyScalar) {
                return "error.safe_user_message_key"
            }
            if r.recoveryAction.rawValue == 0 { return "error.recovery_action" }
            if !Self.keyed(r.diagnosticID, 0, ProtocolLimits.maxDiagnosticIdChars, Self.isDiagnosticIDScalar) {
                return "error.diagnostic_id"
            }
            return nil
        case .deviceStatus(let d):
            if d.hasBatteryPercent && d.batteryPercent > 100 { return "device_status.battery_percent" }
            if d.sims.count > ProtocolLimits.maxSims { return "device_status.sims" }
            var refs = Set<Data>()
            for s in d.sims {
                if !(ProtocolLimits.minSimRefBytes...ProtocolLimits.maxSimRefBytes).contains(s.simRef.count)
                    || !refs.insert(s.simRef).inserted {
                    return "device_status.sims.sim_ref"
                }
                if !Self.boundedText(s.userLabel, 0, ProtocolLimits.maxSimLabelChars) { return "device_status.sims.user_label" }
                if s.serviceState.rawValue == 0 { return "device_status.sims.service_state" }
            }
            return CatalogueValidator.deviceStatusExtension(d)
        case .ready, .heartbeat, .revoke:
            return nil
        default:
            preconditionFailure("catalogue bodies are validated by CatalogueValidator")
        }
    }

    // MARK: - rule helpers (mirrors EnvelopeReceiver.kt)

    /// A defined, non-UNSPECIFIED value of a proto3 open enum.
    private static func known<E: SwiftProtobuf.Enum & CaseIterable>(_ v: E) -> Bool {
        v.rawValue != 0 && E.allCases.contains(v)
    }

    private static func emptyOr(_ d: Data, _ size: Int) -> Bool { d.isEmpty || d.count == size }

    private static func nonceOK(_ d: Data) -> Bool { (1...ProtocolLimits.maxPingNonceBytes).contains(d.count) }

    private static func isControl(_ s: Unicode.Scalar) -> Bool { s.value < 0x20 || (0x7F...0x9F).contains(s.value) }

    /// Length in code points within [min, max], no C0/C1 control characters.
    private static func boundedText(_ s: String, _ min: Int, _ max: Int) -> Bool {
        (min...max).contains(s.unicodeScalars.count) && !s.unicodeScalars.contains(where: isControl)
    }

    private static func keyed(_ s: String, _ min: Int, _ max: Int, _ allowed: (Unicode.Scalar) -> Bool) -> Bool {
        (min...max).contains(s.unicodeScalars.count) && s.unicodeScalars.allSatisfy(allowed)
    }

    private static func isLower(_ s: Unicode.Scalar) -> Bool { (0x61...0x7A).contains(s.value) }
    private static func isUpper(_ s: Unicode.Scalar) -> Bool { (0x41...0x5A).contains(s.value) }
    private static func isDigit(_ s: Unicode.Scalar) -> Bool { (0x30...0x39).contains(s.value) }

    /// `[A-Za-z0-9_:.-]`
    private static func isPrerequisiteKeyScalar(_ s: Unicode.Scalar) -> Bool {
        isLower(s) || isUpper(s) || isDigit(s) || "_:.-".unicodeScalars.contains(s)
    }

    /// `[a-z0-9_.]`
    private static func isUserMessageKeyScalar(_ s: Unicode.Scalar) -> Bool {
        isLower(s) || isDigit(s) || "_.".unicodeScalars.contains(s)
    }

    /// `[A-Za-z0-9_-]`
    private static func isDiagnosticIDScalar(_ s: Unicode.Scalar) -> Bool {
        isLower(s) || isUpper(s) || isDigit(s) || "_-".unicodeScalars.contains(s)
    }
}

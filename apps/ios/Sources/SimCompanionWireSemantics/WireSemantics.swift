import Foundation
import SimCompanionProtocol
import SwiftProtobuf

/// Minimal JSON value with value equality, used for SF1 comparison. Test support only.
public enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public subscript(_ key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }
}

extension JSONValue: Codable {
    public init(from decoder: Swift.Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int64.self) { self = .int(i) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Swift.Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

public enum WireSemanticsError: Error { case badField(String) }

/// SF1 semantic form (packages/test-vectors/differential/README.md) for the swift-protobuf
/// types. Conformance is compared on parsed values, never on re-serialized bytes. uint32 are
/// JSON numbers, uint64 decimal strings, enums raw integers, bytes lowercase hex; unknown
/// fields are not represented.
public enum WireSemantics {
    public static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

    public static func data(_ h: String) throws -> Data {
        var out = Data(capacity: h.count / 2)
        var i = h.startIndex
        while i < h.endIndex {
            let j = h.index(i, offsetBy: 2)
            guard let b = UInt8(h[i..<j], radix: 16) else { throw WireSemanticsError.badField("hex") }
            out.append(b)
            i = j
        }
        return out
    }

    private static func u32(_ v: UInt32) -> JSONValue { .int(Int64(v)) }
    private static func u64(_ v: UInt64) -> JSONValue { .string(String(v)) }
    private static func e(_ raw: Int) -> JSONValue { .int(Int64(raw)) }

    public static func toSemantic(_ m: SCv1_Envelope) -> JSONValue {
        .object([
            "protocol_major": u32(m.protocolMajor),
            "protocol_minor": u32(m.protocolMinor),
            "message_id": .string(hex(m.messageID)),
            "correlation_id": .string(hex(m.correlationID)),
            "session_id": .string(hex(m.sessionID)),
            "direction": e(m.direction.rawValue),
            "channel": e(m.channel.rawValue),
            "sequence": u64(m.sequence),
            "operation_id": .string(hex(m.operationID)),
            "sent_session_ms": u64(m.sentSessionMs),
            "ttl_ms": u32(m.ttlMs),
            "body": body(m.body),
        ])
    }

    private static func body(_ b: SCv1_Envelope.OneOf_Body?) -> JSONValue {
        guard let b else { return .null }
        let (type, fields): (String, [String: JSONValue])
        switch b {
        case .hello(let h):
            (type, fields) = ("hello", [
                "role": e(h.role.rawValue),
                "min_protocol_major": u32(h.minProtocolMajor),
                "max_protocol_major": u32(h.maxProtocolMajor),
                "max_protocol_minor": u32(h.maxProtocolMinor),
                "app_version": .string(h.appVersion),
                "max_record_bytes": u32(h.maxRecordBytes),
            ])
        case .capabilities(let c):
            (type, fields) = ("capabilities", ["reports": .array(c.reports.map { r in
                .object([
                    "id": e(r.id.rawValue),
                    "state": e(r.state.rawValue),
                    "missing_prerequisites": .array(r.missingPrerequisites.map { .string($0) }),
                ])
            })])
        case .ready: (type, fields) = ("ready", [:])
        case .revoke: (type, fields) = ("revoke", [:])
        case .heartbeat(let h): (type, fields) = ("heartbeat", ["sent_session_ms": u64(h.sentSessionMs)])
        case .close(let c): (type, fields) = ("close", ["reason": e(c.reason.rawValue)])
        case .ping(let p): (type, fields) = ("ping", ["nonce": .string(hex(p.nonce))])
        case .pong(let p): (type, fields) = ("pong", ["nonce": .string(hex(p.nonce))])
        case .error(let r):
            (type, fields) = ("error", [
                "code": e(r.code.rawValue),
                "category": e(r.category.rawValue),
                "retryable": .bool(r.retryable),
                "operation_id": .string(hex(r.operationID)),
                "safe_user_message_key": .string(r.safeUserMessageKey),
                "recovery_action": e(r.recoveryAction.rawValue),
                "diagnostic_id": .string(r.diagnosticID),
            ])
        case .deviceStatus(let d):
            (type, fields) = ("device_status", [
                "battery_percent": d.hasBatteryPercent ? u32(d.batteryPercent) : .null,
                "charging": d.hasCharging ? .bool(d.charging) : .null,
                "sims": .array(d.sims.map { s in
                    .object([
                        "sim_ref": .string(hex(s.simRef)),
                        "user_label": .string(s.userLabel),
                        "service_state": e(s.serviceState.rawValue),
                        "slot_index": s.hasSlotIndex ? u32(s.slotIndex) : .null,
                        "carrier_name": .string(s.carrierName),
                        "signal_level": s.hasSignalLevel ? u32(s.signalLevel) : .null,
                        "roaming": .bool(s.roaming),
                        "default_for_calls": .bool(s.defaultForCalls),
                        "default_for_sms": .bool(s.defaultForSms),
                    ])
                }),
                "roles_held": .array(d.rolesHeld.map { e($0.rawValue) }),
                "features": .array(d.features.map { e($0.rawValue) }),
                "revision": u64(d.revision),
            ])
        default:
            guard let (t, f) = CatalogueSemantics.body(b) else { return .null }
            return .object(["type": .string(t), "fields": f])
        }
        return .object(["type": .string(type), "fields": .object(fields)])
    }

    // MARK: - SF1 -> message (differential tool encoder)

    private static func int(_ v: JSONValue?, _ name: String) throws -> Int64 {
        guard case .int(let i) = v else { throw WireSemanticsError.badField(name) }
        return i
    }

    private static func str(_ v: JSONValue?, _ name: String) throws -> String {
        guard case .string(let s) = v else { throw WireSemanticsError.badField(name) }
        return s
    }

    private static func u32(_ v: JSONValue?, _ name: String) throws -> UInt32 {
        guard let x = UInt32(exactly: try int(v, name)) else { throw WireSemanticsError.badField(name) }
        return x
    }

    private static func u64(_ v: JSONValue?, _ name: String) throws -> UInt64 {
        guard let x = UInt64(try str(v, name)) else { throw WireSemanticsError.badField(name) }
        return x
    }

    private static func raw(_ v: JSONValue?, _ name: String) throws -> Int { Int(try int(v, name)) }

    private static func array(_ v: JSONValue?, _ name: String) throws -> [JSONValue] {
        guard case .array(let a) = v else { throw WireSemanticsError.badField(name) }
        return a
    }

    public static func fromSemantic(_ o: JSONValue) throws -> SCv1_Envelope {
        var m = SCv1_Envelope()
        m.protocolMajor = try u32(o["protocol_major"], "protocol_major")
        m.protocolMinor = try u32(o["protocol_minor"], "protocol_minor")
        m.messageID = try data(str(o["message_id"], "message_id"))
        m.correlationID = try data(str(o["correlation_id"], "correlation_id"))
        m.sessionID = try data(str(o["session_id"], "session_id"))
        m.direction = SCv1_Direction(rawValue: try raw(o["direction"], "direction"))!
        m.channel = SCv1_Channel(rawValue: try raw(o["channel"], "channel"))!
        m.sequence = try u64(o["sequence"], "sequence")
        m.operationID = try data(str(o["operation_id"], "operation_id"))
        m.sentSessionMs = try u64(o["sent_session_ms"], "sent_session_ms")
        m.ttlMs = try u32(o["ttl_ms"], "ttl_ms")
        guard let b = o["body"], b != .null else { return m }
        let f = b["fields"]
        switch try str(b["type"], "type") {
        case "hello":
            var h = SCv1_Hello()
            h.role = SCv1_PeerRole(rawValue: try raw(f?["role"], "role"))!
            h.minProtocolMajor = try u32(f?["min_protocol_major"], "min_protocol_major")
            h.maxProtocolMajor = try u32(f?["max_protocol_major"], "max_protocol_major")
            h.maxProtocolMinor = try u32(f?["max_protocol_minor"], "max_protocol_minor")
            h.appVersion = try str(f?["app_version"], "app_version")
            h.maxRecordBytes = try u32(f?["max_record_bytes"], "max_record_bytes")
            m.hello = h
        case "capabilities":
            var c = SCv1_Capabilities()
            c.reports = try array(f?["reports"], "reports").map { r in
                var x = SCv1_CapabilityReport()
                x.id = SCv1_CapabilityId(rawValue: try raw(r["id"], "id"))!
                x.state = SCv1_CapabilityState(rawValue: try raw(r["state"], "state"))!
                x.missingPrerequisites = try array(r["missing_prerequisites"], "missing_prerequisites").map { try str($0, "key") }
                return x
            }
            m.capabilities = c
        case "ready": m.ready = SCv1_Ready()
        case "revoke": m.revoke = SCv1_Revoke()
        case "heartbeat":
            var h = SCv1_Heartbeat()
            h.sentSessionMs = try u64(f?["sent_session_ms"], "sent_session_ms")
            m.heartbeat = h
        case "close":
            var c = SCv1_Close()
            c.reason = SCv1_CloseReason(rawValue: try raw(f?["reason"], "reason"))!
            m.close = c
        case "ping":
            var p = SCv1_Ping()
            p.nonce = try data(str(f?["nonce"], "nonce"))
            m.ping = p
        case "pong":
            var p = SCv1_Pong()
            p.nonce = try data(str(f?["nonce"], "nonce"))
            m.pong = p
        case "error":
            var r = SCv1_ErrorReport()
            r.code = SCv1_ErrorCode(rawValue: try raw(f?["code"], "code"))!
            r.category = SCv1_ErrorCategory(rawValue: try raw(f?["category"], "category"))!
            guard case .bool(let retryable) = f?["retryable"] else { throw WireSemanticsError.badField("retryable") }
            r.retryable = retryable
            r.operationID = try data(str(f?["operation_id"], "operation_id"))
            r.safeUserMessageKey = try str(f?["safe_user_message_key"], "safe_user_message_key")
            r.recoveryAction = SCv1_RecoveryAction(rawValue: try raw(f?["recovery_action"], "recovery_action"))!
            r.diagnosticID = try str(f?["diagnostic_id"], "diagnostic_id")
            m.error = r
        case "device_status":
            var d = SCv1_DeviceStatus()
            if let bp = f?["battery_percent"], bp != .null { d.batteryPercent = try u32(bp, "battery_percent") }
            if case .bool(let ch)? = f?["charging"] { d.charging = ch }
            d.sims = try array(f?["sims"], "sims").map { s in
                var x = SCv1_SimStatus()
                x.simRef = try data(str(s["sim_ref"], "sim_ref"))
                x.userLabel = try str(s["user_label"], "user_label")
                x.serviceState = SCv1_CellularServiceState(rawValue: try raw(s["service_state"], "service_state"))!
                if let v = s["slot_index"], v != .null { x.slotIndex = try u32(v, "slot_index") }
                x.carrierName = try str(s["carrier_name"], "carrier_name")
                if let v = s["signal_level"], v != .null { x.signalLevel = try u32(v, "signal_level") }
                guard case .bool(let roaming) = s["roaming"], case .bool(let dv) = s["default_for_calls"],
                      case .bool(let dsms) = s["default_for_sms"] else { throw WireSemanticsError.badField("sim flags") }
                (x.roaming, x.defaultForCalls, x.defaultForSms) = (roaming, dv, dsms)
                return x
            }
            d.rolesHeld = try array(f?["roles_held"], "roles_held").map { SCv1_GatewayRole(rawValue: try raw($0, "role"))! }
            d.features = try array(f?["features"], "features").map { SCv1_CatalogueFeature(rawValue: try raw($0, "feature"))! }
            d.revision = try u64(f?["revision"], "revision")
            m.deviceStatus = d
        case let other:
            guard try CatalogueSemantics.setBody(&m, other, f) else { throw WireSemanticsError.badField("body type \(other)") }
        }
        return m
    }
}

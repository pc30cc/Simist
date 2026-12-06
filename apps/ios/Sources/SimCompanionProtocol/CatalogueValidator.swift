import Foundation
import SwiftProtobuf

/// Mirrors constants.json `catalogue` (MESSAGES.md). CatalogueTests fail if they drift. PROPOSED defaults.
public enum CatalogueLimits {
    public static let protocolMinor = 1
    public static let maxCursorBytes = 64
    public static let maxPageItems = 50
    public static let maxIdRanges = 256
    public static let maxModifyIds = 100
    public static let minRefBytes = 8
    public static let maxRefBytes = 16
    public static let maxSmsBodyChars = 4000
    public static let maxSmsSegments = 255
    public static let maxAddressChars = 64
    public static let maxNumberChars = 40
    public static let maxDestinationDigits = 20
    public static let maxNameChars = 128
    public static let maxLabelChars = 32
    public static let maxContactPhones = 16
    public static let contactStableIdBytes = 16
    public static let maxCarrierNameChars = 64
    public static let maxSignalLevel = 4
    public static let maxSlotIndex = 3
    public static let maxRoles = 4
    public static let maxFeatures = 32
    public static let maxCalls = 4
    public static let maxCallActions = 8
    public static let maxDtmfDigits = 32
    public static let maxUssdCodeChars = 32
    public static let maxUssdTextChars = 512
    public static let l2capMinPsm = 128
    public static let l2capMaxPsm = 255
    public static let maxL2capOfferValidMs = 30000

    /// Name → value, keyed like constants.json (parity test).
    public static let all: [String: Int] = [
        "protocol_minor": protocolMinor, "max_cursor_bytes": maxCursorBytes, "max_page_items": maxPageItems,
        "max_id_ranges": maxIdRanges, "max_modify_ids": maxModifyIds, "min_ref_bytes": minRefBytes,
        "max_ref_bytes": maxRefBytes, "max_sms_body_chars": maxSmsBodyChars, "max_sms_segments": maxSmsSegments,
        "max_address_chars": maxAddressChars, "max_number_chars": maxNumberChars,
        "max_destination_digits": maxDestinationDigits, "max_name_chars": maxNameChars,
        "max_label_chars": maxLabelChars, "max_contact_phones": maxContactPhones,
        "contact_stable_id_bytes": contactStableIdBytes,
        "max_carrier_name_chars": maxCarrierNameChars, "max_signal_level": maxSignalLevel,
        "max_slot_index": maxSlotIndex, "max_roles": maxRoles, "max_features": maxFeatures, "max_calls": maxCalls,
        "max_call_actions": maxCallActions, "max_dtmf_digits": maxDtmfDigits, "max_ussd_code_chars": maxUssdCodeChars,
        "max_ussd_text_chars": maxUssdTextChars, "l2cap_min_psm": l2capMinPsm, "l2cap_max_psm": l2capMaxPsm,
        "max_l2cap_offer_valid_ms": maxL2capOfferValidMs,
    ]
}

/// Admission and body rules of the application message catalogue (packages/protocol/MESSAGES.md §2, §4),
/// called by `EnvelopeReceiver` after the EV1 binding checks. Decisions on parsed values only.
public enum CatalogueValidator {
    public enum Flow: String, Sendable { case gatewayToCompanion = "GATEWAY_TO_COMPANION",
                                             companionToGateway = "COMPANION_TO_GATEWAY", both = "BOTH" }

    public struct Admission: Sendable {
        public let flow: Flow
        public let channels: Set<Int>
    }

    /// Body name (the proto oneof field name) of a catalogue body, or nil for an EV1 1.0 body.
    public static func name(_ b: SCv1_Envelope.OneOf_Body) -> String? {
        switch b {
        case .l2CapOffer: "l2cap_offer"
        case .l2CapBind: "l2cap_bind"
        case .l2CapRelease: "l2cap_release"
        case .operationUpdate: "operation_update"
        case .statusRequest: "status_request"
        case .smsPage: "sms_page"
        case .smsEvent: "sms_event"
        case .smsSend: "sms_send"
        case .smsModify: "sms_modify"
        case .callState: "call_state"
        case .callSnapshot: "call_snapshot"
        case .callCommand: "call_command"
        case .callDial: "call_dial"
        case .missedCall: "missed_call"
        case .syncRequest: "sync_request"
        case .reconcileRequest: "reconcile_request"
        case .reconcileResult: "reconcile_result"
        case .datasetChanged: "dataset_changed"
        case .contactsPage: "contacts_page"
        case .callLogPage: "call_log_page"
        case .ussdRequest: "ussd_request"
        case .ussdResponse: "ussd_response"
        case .ussdSessionEnded: "ussd_session_ended"
        case .syntheticEvent: "synthetic_event"
        case .hello, .capabilities, .ready, .heartbeat, .close, .revoke, .ping, .pong, .error, .deviceStatus: nil
        }
    }

    private static let control = 1, bulk = 2, media = 3

    /// MESSAGES.md §2 (constants.json `catalogue.bodies`).
    public static let admission: [String: Admission] = [
        "l2cap_offer": .init(flow: .gatewayToCompanion, channels: [control]),
        "l2cap_bind": .init(flow: .companionToGateway, channels: [control, bulk, media]),
        "l2cap_release": .init(flow: .both, channels: [control]),
        "synthetic_event": .init(flow: .gatewayToCompanion, channels: [control]), // debug builds only (MESSAGES.md §12)
        "operation_update": .init(flow: .gatewayToCompanion, channels: [control]),
        "status_request": .init(flow: .companionToGateway, channels: [control]),
        "sms_page": .init(flow: .gatewayToCompanion, channels: [control, bulk]),
        "sms_event": .init(flow: .gatewayToCompanion, channels: [control]),
        "sms_send": .init(flow: .companionToGateway, channels: [control]),
        "sms_modify": .init(flow: .companionToGateway, channels: [control]),
        "call_state": .init(flow: .gatewayToCompanion, channels: [control]),
        "call_snapshot": .init(flow: .gatewayToCompanion, channels: [control]),
        "call_command": .init(flow: .companionToGateway, channels: [control]),
        "call_dial": .init(flow: .companionToGateway, channels: [control]),
        "missed_call": .init(flow: .gatewayToCompanion, channels: [control]),
        "sync_request": .init(flow: .companionToGateway, channels: [control, bulk]),
        "reconcile_request": .init(flow: .companionToGateway, channels: [control, bulk]),
        "reconcile_result": .init(flow: .gatewayToCompanion, channels: [control, bulk]),
        "dataset_changed": .init(flow: .gatewayToCompanion, channels: [control]),
        "contacts_page": .init(flow: .gatewayToCompanion, channels: [control, bulk]),
        "call_log_page": .init(flow: .gatewayToCompanion, channels: [control, bulk]),
        "ussd_request": .init(flow: .companionToGateway, channels: [control]),
        "ussd_response": .init(flow: .gatewayToCompanion, channels: [control]),
        "ussd_session_ended": .init(flow: .gatewayToCompanion, channels: [control]),
    ]

    private static let operationBodies: Set<String> = ["sms_send", "sms_modify", "call_command", "call_dial", "ussd_request"]
    private static let correlatedBodies: Set<String> = ["sms_page", "contacts_page", "call_log_page", "reconcile_result"]

    /// MESSAGES.md §2: channel, direction and minor.
    public static func admitted(_ name: String, _ e: SCv1_Envelope) -> Bool {
        guard let a = admission[name] else { return false }
        let directionOK: Bool
        switch a.flow {
        case .gatewayToCompanion: directionOK = e.direction.rawValue == SCv1_Direction.gatewayToCompanion.rawValue
        case .companionToGateway: directionOK = e.direction.rawValue == SCv1_Direction.companionToGateway.rawValue
        case .both: directionOK = true
        }
        return a.channels.contains(e.channel.rawValue) && directionOK && e.protocolMinor >= UInt32(CatalogueLimits.protocolMinor)
    }

    // Binding enums (MESSAGES.md §3): only these raw values are accepted.
    private static let knownDataset = 1...3
    private static let knownSmsEventKind = 1...3
    private static let knownModifyAction = 1...2
    private static let knownCallAction = 1...6
    private static let knownL2capPurpose = 1...2

    private static let stateFailed = 6, stateRefused = 8
    private static let stateNoError = 1...5
    private static let callEnded = 8
    private static let callStatusKnown = 1...9
    private static let actionDTMF = 6
    private static let presentationAllowed = 1
    private static let phoneTypeCustom = 6
    private static let eventRemoved = 3

    /// First violated rule of MESSAGES.md §4 for the catalogue body `name`, or nil.
    public static func violation(_ name: String, _ body: SCv1_Envelope.OneOf_Body, _ e: SCv1_Envelope) -> String? {
        if operationBodies.contains(name) && e.operationID.count != ProtocolLimits.operationIdBytes { return "\(name).operation_id" }
        if correlatedBodies.contains(name) && e.correlationID.isEmpty { return "\(name).correlation_id" }
        switch body {
        case .l2CapOffer(let b):
            if b.offerID.count != 16 { return "l2cap_offer.offer_id" }
            if !(UInt32(CatalogueLimits.l2capMinPsm)...UInt32(CatalogueLimits.l2capMaxPsm)).contains(b.psm) { return "l2cap_offer.psm" }
            if !knownL2capPurpose.contains(b.purpose.rawValue) { return "l2cap_offer.purpose" }
            if !(1...UInt32(CatalogueLimits.maxL2capOfferValidMs)).contains(b.validForMs) { return "l2cap_offer.valid_for_ms" }
        case .l2CapBind(let b):
            if b.offerID.count != 16 { return "l2cap_bind.offer_id" }
            if !knownL2capPurpose.contains(b.purpose.rawValue) { return "l2cap_bind.purpose" }
        case .l2CapRelease(let b):
            if b.offerID.count != 16 { return "l2cap_release.offer_id" }
            if b.reason.rawValue == 0 { return "l2cap_release.reason" }
        case .syntheticEvent(let b):
            if b.seq == 0 { return "synthetic_event.seq" }
        case .operationUpdate(let b):
            return operationUpdate(b, e)
        case .statusRequest:
            return nil
        case .smsPage(let b):
            if b.messages.count > CatalogueLimits.maxPageItems { return "sms_page.messages" }
            var seen = Set<UInt64>()
            for m in b.messages { if let f = smsMessage("sms_page.messages", m, &seen, track: true) { return f } }
            if !cursor(b.nextCursor, required: true) { return "sms_page.next_cursor" }
        case .smsEvent(let b):
            if !knownSmsEventKind.contains(b.kind.rawValue) { return "sms_event.kind" }
            if b.kind.rawValue != eventRemoved {
                if !b.hasMessage { return "sms_event.message" }
                var none = Set<UInt64>()
                if let f = smsMessage("sms_event.message", b.message, &none, track: false) { return f }
                if b.removedID != 0 { return "sms_event.removed_id" }
            } else {
                if b.hasMessage { return "sms_event.message" }
                if b.removedID == 0 { return "sms_event.removed_id" }
            }
            if b.eventSeq == 0 { return "sms_event.event_seq" }
        case .smsSend(let b):
            if !ref(b.simRef, optional: false) { return "sms_send.sim_ref" }
            if !destination(b.destination) { return "sms_send.destination" }
            if !bodyText(b.body, 1, CatalogueLimits.maxSmsBodyChars) { return "sms_send.body" }
        case .smsModify(let b):
            if !knownModifyAction.contains(b.action.rawValue) { return "sms_modify.action" }
            if !(1...CatalogueLimits.maxModifyIds).contains(b.ids.count) || !uniqueNonZero(b.ids) { return "sms_modify.ids" }
        case .callState(let b):
            var none = Set<Data>()
            return callState("call_state", b, &none, track: false)
        case .callSnapshot(let b):
            if b.calls.count > CatalogueLimits.maxCalls { return "call_snapshot.calls" }
            var seen = Set<Data>()
            for c in b.calls { if let f = callState("call_snapshot.calls", c, &seen, track: true) { return f } }
        case .callCommand(let b):
            if !ref(b.callRef, optional: false) { return "call_command.call_ref" }
            if !knownCallAction.contains(b.action.rawValue) { return "call_command.action" }
            if b.action.rawValue == actionDTMF {
                let s = b.dtmfDigits.unicodeScalars
                if !(1...CatalogueLimits.maxDtmfDigits).contains(s.count) || !s.allSatisfy(isDTMF) { return "call_command.dtmf_digits" }
            } else if !b.dtmfDigits.isEmpty {
                return "call_command.dtmf_digits"
            }
        case .callDial(let b):
            if !ref(b.simRef, optional: false) { return "call_dial.sim_ref" }
            if !destination(b.number) { return "call_dial.number" }
        case .missedCall(let b):
            if !ref(b.callRef, optional: false) { return "missed_call.call_ref" }
            if let f = presentedNumber("missed_call", b.number, b.presentation.rawValue) { return f }
            if !ref(b.simRef, optional: true) { return "missed_call.sim_ref" }
            if b.startedMs == 0 { return "missed_call.started_ms" }
        case .syncRequest(let b):
            if !knownDataset.contains(b.dataset.rawValue) { return "sync_request.dataset" }
            if !cursor(b.cursor, required: false) { return "sync_request.cursor" }
            if !(1...UInt32(CatalogueLimits.maxPageItems)).contains(b.pageSize) { return "sync_request.page_size" }
            if !ranges(b.fetchIds, nil) || (!b.fetchIds.isEmpty && !b.cursor.isEmpty) { return "sync_request.fetch_ids" }
        case .reconcileRequest(let b):
            if !knownDataset.contains(b.dataset.rawValue) { return "reconcile_request.dataset" }
            if !b.hasWindow || !window(b.window) { return "reconcile_request.window" }
            if !ranges(b.held, b.window) { return "reconcile_request.held" }
        case .reconcileResult(let b):
            if !knownDataset.contains(b.dataset.rawValue) { return "reconcile_result.dataset" }
            if !b.hasWindow || !window(b.window) { return "reconcile_result.window" }
            if !ranges(b.removed, b.window) { return "reconcile_result.removed" }
            if !ranges(b.missing, b.window) { return "reconcile_result.missing" }
        case .datasetChanged(let b):
            if b.dataset.rawValue == 0 { return "dataset_changed.dataset" }
            if b.eventSeq == 0 { return "dataset_changed.event_seq" }
        case .contactsPage(let b):
            return contactsPage(b)
        case .callLogPage(let b):
            return callLogPage(b)
        case .ussdRequest(let b):
            if !ref(b.simRef, optional: false) { return "ussd_request.sim_ref" }
            if !ussdCode(b.code) { return "ussd_request.code" }
        case .ussdResponse(let b):
            if b.operationID.count != ProtocolLimits.operationIdBytes { return "ussd_response.operation_id" }
            if !bodyText(b.text, 0, CatalogueLimits.maxUssdTextChars) { return "ussd_response.text" }
        case .ussdSessionEnded(let b):
            if b.operationID.count != ProtocolLimits.operationIdBytes { return "ussd_session_ended.operation_id" }
            if b.reason.rawValue == 0 { return "ussd_session_ended.reason" }
        case .hello, .capabilities, .ready, .heartbeat, .close, .revoke, .ping, .pong, .error, .deviceStatus:
            preconditionFailure("not a catalogue body")
        }
        return nil
    }

    /// Minor-1 rules of device_status (MESSAGES.md §4.1), after the EV1 1.0 rules.
    public static func deviceStatusExtension(_ d: SCv1_DeviceStatus) -> String? {
        for s in d.sims {
            if s.hasSlotIndex && s.slotIndex > UInt32(CatalogueLimits.maxSlotIndex) { return "device_status.sims.slot_index" }
            if !plainText(s.carrierName, 0, CatalogueLimits.maxCarrierNameChars) { return "device_status.sims.carrier_name" }
            if s.hasSignalLevel && s.signalLevel > UInt32(CatalogueLimits.maxSignalLevel) { return "device_status.sims.signal_level" }
        }
        let roles = d.rolesHeld.map(\.rawValue)
        if roles.count > CatalogueLimits.maxRoles || !uniqueNonZero(roles) { return "device_status.roles_held" }
        let features = d.features.map(\.rawValue)
        if features.count > CatalogueLimits.maxFeatures || !uniqueNonZero(features) { return "device_status.features" }
        return nil
    }

    private static func operationUpdate(_ b: SCv1_OperationUpdate, _ e: SCv1_Envelope) -> String? {
        if b.operationID.count != ProtocolLimits.operationIdBytes || (!e.operationID.isEmpty && e.operationID != b.operationID) {
            return "operation_update.operation_id"
        }
        if b.kind.rawValue == 0 { return "operation_update.kind" }
        let state = b.state.rawValue
        if state == 0 { return "operation_update.state" }
        if b.revision == 0 { return "operation_update.revision" }
        if (state == stateFailed || state == stateRefused) && b.errorCode.rawValue == 0 { return "operation_update.error_code" }
        if stateNoError.contains(state) && b.errorCode.rawValue != 0 { return "operation_update.error_code" }
        if !ref(b.callRef, optional: true) { return "operation_update.call_ref" }
        let n = UInt64(b.segmentCount)
        if n > UInt64(CatalogueLimits.maxSmsSegments) { return "operation_update.segment_count" }
        let sent = UInt64(b.segmentsSent), delivered = UInt64(b.segmentsDelivered), failed = UInt64(b.segmentsFailed)
        if sent > n || delivered > n || failed > n || sent + failed > n { return "operation_update.segments" }
        return nil
    }

    private static func smsMessage(_ p: String, _ m: SCv1_SmsMessage, _ seen: inout Set<UInt64>, track: Bool) -> String? {
        if m.id == 0 || (track && !seen.insert(m.id).inserted) { return "\(p).id" }
        if !plainText(m.address, 0, CatalogueLimits.maxAddressChars) { return "\(p).address" }
        if m.box.rawValue == 0 { return "\(p).box" }
        if !bodyText(m.body, 0, CatalogueLimits.maxSmsBodyChars) { return "\(p).body" }
        if m.timestampMs == 0 { return "\(p).timestamp_ms" }
        if !ref(m.simRef, optional: true) { return "\(p).sim_ref" }
        if !(m.operationID.isEmpty || m.operationID.count == ProtocolLimits.operationIdBytes) { return "\(p).operation_id" }
        if m.segmentCount > UInt32(CatalogueLimits.maxSmsSegments) { return "\(p).segment_count" }
        return nil
    }

    private static func callState(_ p: String, _ c: SCv1_CallState, _ seen: inout Set<Data>, track: Bool) -> String? {
        if !ref(c.callRef, optional: false) || (track && !seen.insert(c.callRef).inserted) { return "\(p).call_ref" }
        if c.revision == 0 { return "\(p).revision" }
        if c.direction.rawValue == 0 { return "\(p).direction" }
        let status = c.status.rawValue
        if status == 0 { return "\(p).status" }
        if !ref(c.simRef, optional: true) { return "\(p).sim_ref" }
        if !numberCharset(c.number) { return "\(p).number" }
        if c.presentation.rawValue == 0 { return "\(p).presentation" }
        if !c.number.isEmpty && c.presentation.rawValue != presentationAllowed { return "\(p).number" }
        let actions = c.supportedActions.map(\.rawValue)
        if actions.count > CatalogueLimits.maxCallActions || !uniqueNonZero(actions) { return "\(p).supported_actions" }
        if status == callEnded && c.endCause.rawValue == 0 { return "\(p).end_cause" }
        if callStatusKnown.contains(status) && status != callEnded && c.endCause.rawValue != 0 { return "\(p).end_cause" }
        if !(c.operationID.isEmpty || c.operationID.count == ProtocolLimits.operationIdBytes) { return "\(p).operation_id" }
        if c.emergency && !actions.isEmpty { return "\(p).emergency" }
        return nil
    }

    private static func presentedNumber(_ p: String, _ number: String, _ presentation: Int) -> String? {
        if !numberCharset(number) { return "\(p).number" }
        if presentation == 0 { return "\(p).presentation" }
        if !number.isEmpty && presentation != presentationAllowed { return "\(p).number" }
        return nil
    }

    private static func contactsPage(_ b: SCv1_ContactsPage) -> String? {
        if b.contacts.count > CatalogueLimits.maxPageItems { return "contacts_page.contacts" }
        let p = "contacts_page.contacts"
        var seen = Set<UInt64>()
        var seenStable = Set<Data>()
        for c in b.contacts {
            if c.id == 0 || !seen.insert(c.id).inserted { return "\(p).id" }
            if !plainText(c.displayName, 0, CatalogueLimits.maxNameChars) { return "\(p).display_name" }
            if !plainText(c.organization, 0, CatalogueLimits.maxNameChars) { return "\(p).organization" }
            if c.phones.count > CatalogueLimits.maxContactPhones { return "\(p).phones" }
            for ph in c.phones {
                let s = ph.number.unicodeScalars
                if !(1...CatalogueLimits.maxNumberChars).contains(s.count) || !s.allSatisfy(isStoredNumber) { return "\(p).phones.number" }
                if ph.type.rawValue == 0 { return "\(p).phones.type" }
                if !plainText(ph.label, 0, CatalogueLimits.maxLabelChars) || (!ph.label.isEmpty && ph.type.rawValue != phoneTypeCustom) {
                    return "\(p).phones.label"
                }
            }
            // Empty (a gateway built before the field) or exactly contactStableIdBytes; unique when set.
            let sid = c.stableID
            if !(sid.isEmpty || sid.count == CatalogueLimits.contactStableIdBytes) || (!sid.isEmpty && !seenStable.insert(sid).inserted) {
                return "\(p).stable_id"
            }
        }
        return cursor(b.nextCursor, required: true) ? nil : "contacts_page.next_cursor"
    }

    private static func callLogPage(_ b: SCv1_CallLogPage) -> String? {
        if b.entries.count > CatalogueLimits.maxPageItems { return "call_log_page.entries" }
        let p = "call_log_page.entries"
        var seen = Set<UInt64>()
        for c in b.entries {
            if c.id == 0 || !seen.insert(c.id).inserted { return "\(p).id" }
            if let f = presentedNumber(p, c.number, c.presentation.rawValue) { return f }
            if c.type.rawValue == 0 { return "\(p).type" }
            if c.startedMs == 0 { return "\(p).started_ms" }
            if !ref(c.simRef, optional: true) { return "\(p).sim_ref" }
        }
        return cursor(b.nextCursor, required: true) ? nil : "call_log_page.next_cursor"
    }

    // MARK: - helpers (MESSAGES.md §3; mirrors CatalogueValidator.kt)

    private static func isControl(_ s: Unicode.Scalar) -> Bool { s.value < 0x20 || (0x7F...0x9F).contains(s.value) }
    private static func isDigit(_ s: Unicode.Scalar) -> Bool { (0x30...0x39).contains(s.value) }

    /// min..max code points, no C0/C1 control characters.
    static func plainText(_ s: String, _ min: Int, _ max: Int) -> Bool {
        (min...max).contains(s.unicodeScalars.count) && !s.unicodeScalars.contains(where: isControl)
    }

    /// min..max code points; control characters other than TAB, LF, CR are not allowed.
    static func bodyText(_ s: String, _ min: Int, _ max: Int) -> Bool {
        (min...max).contains(s.unicodeScalars.count)
            && !s.unicodeScalars.contains { isControl($0) && $0 != "\t" && $0 != "\n" && $0 != "\r" }
    }

    private static func ref(_ d: Data, optional: Bool) -> Bool {
        (optional && d.isEmpty) || (CatalogueLimits.minRefBytes...CatalogueLimits.maxRefBytes).contains(d.count)
    }

    private static func cursor(_ d: Data, required: Bool) -> Bool {
        ((required ? 1 : 0)...CatalogueLimits.maxCursorBytes).contains(d.count)
    }

    /// `\+?[0-9]{1,max_destination_digits}`
    private static func destination(_ s: String) -> Bool {
        var digits = Substring.UnicodeScalarView(s.unicodeScalars)
        if digits.first == "+" { digits = digits.dropFirst() }
        return (1...CatalogueLimits.maxDestinationDigits).contains(digits.count) && digits.allSatisfy(isDigit)
    }

    /// `[0-9+*#]*`, at most max_number_chars.
    private static func numberCharset(_ s: String) -> Bool {
        s.unicodeScalars.count <= CatalogueLimits.maxNumberChars && s.unicodeScalars.allSatisfy { isDigit($0) || "+*#".unicodeScalars.contains($0) }
    }

    /// `[0-9+*#,;() ./-]`
    private static func isStoredNumber(_ s: Unicode.Scalar) -> Bool { isDigit(s) || "+*#,;() ./-".unicodeScalars.contains(s) }

    /// `[0-9*#A-D]`
    private static func isDTMF(_ s: Unicode.Scalar) -> Bool { isDigit(s) || "*#ABCD".unicodeScalars.contains(s) }

    /// `[*#][0-9*#]+#`, at most max_ussd_code_chars.
    private static func ussdCode(_ s: String) -> Bool {
        let u = Array(s.unicodeScalars)
        guard u.count >= 3, u.count <= CatalogueLimits.maxUssdCodeChars, u.first == "*" || u.first == "#", u.last == "#" else {
            return false
        }
        return u[1..<(u.count - 1)].allSatisfy { isDigit($0) || $0 == "*" || $0 == "#" }
    }

    private static func uniqueNonZero<T: Hashable & BinaryInteger>(_ v: [T]) -> Bool {
        !v.contains(0) && Set(v).count == v.count
    }

    private static func window(_ w: SCv1_IdRange) -> Bool { w.first >= 1 && w.first <= w.last }

    /// count <= max_id_ranges; each 1 <= first <= last; strictly ascending, not overlapping; inside the window.
    private static func ranges(_ list: [SCv1_IdRange], _ window: SCv1_IdRange?) -> Bool {
        if list.count > CatalogueLimits.maxIdRanges { return false }
        var prev: UInt64?
        for r in list {
            if r.first < 1 || r.first > r.last { return false }
            if let prev, r.first <= prev { return false }
            if let w = window, r.first < w.first || r.last > w.last { return false }
            prev = r.last
        }
        return true
    }
}

/// The explicit intent of a sensitive command (ENVELOPE.md §9, MESSAGES.md §6), compared as parsed values when an
/// operation id is seen again: equal → return the recorded outcome; different → OPERATION_CONFLICT. Never a hash
/// of serialized bytes. nil for bodies that are not journaled commands.
public enum OperationIntent: Equatable, Sendable {
    case smsSend(simRef: Data, destination: String, body: String, requestDeliveryReport: Bool)
    /// The ids are a set: order and the wire form do not change the intent.
    case smsModify(action: Int, ids: Set<UInt64>)
    case callCommand(callRef: Data, action: Int, dtmfDigits: String)
    case callDial(simRef: Data, number: String)
    case ussdRequest(simRef: Data, code: String)

    public static func of(_ e: SCv1_Envelope) -> OperationIntent? {
        switch e.body {
        case .smsSend(let b)?:
            return .smsSend(simRef: b.simRef, destination: b.destination, body: b.body,
                            requestDeliveryReport: b.requestDeliveryReport)
        case .smsModify(let b)?: return .smsModify(action: b.action.rawValue, ids: Set(b.ids))
        case .callCommand(let b)?: return .callCommand(callRef: b.callRef, action: b.action.rawValue, dtmfDigits: b.dtmfDigits)
        case .callDial(let b)?: return .callDial(simRef: b.simRef, number: b.number)
        case .ussdRequest(let b)?: return .ussdRequest(simRef: b.simRef, code: b.code)
        default: return nil
        }
    }
}

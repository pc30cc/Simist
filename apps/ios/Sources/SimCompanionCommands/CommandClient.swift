// The companion's typed client for the application message catalogue (MESSAGES.md, protocol 1.1; WS-C).
// Linux-testable: no UIKit, no CoreBluetooth. The app hands it `LinkDriver.send` and the envelopes the driver passes on.

import Foundation
import SimCompanionProtocol

/// Kinds of journaled operations, as the user sees them.
public enum CommandKind: String, Sendable, Equatable {
    case smsSend, smsMarkRead, smsDelete, callDial, callAnswer, callReject, callEnd, callHold, callUnhold, callDtmf, ussd

    init?(_ k: SCv1_OperationKind) {
        switch k {
        case .smsSend: self = .smsSend
        case .smsMarkRead: self = .smsMarkRead
        case .smsDelete: self = .smsDelete
        case .callDial: self = .callDial
        case .callAnswer: self = .callAnswer
        case .callReject: self = .callReject
        case .callEnd: self = .callEnd
        case .callHold: self = .callHold
        case .callUnhold: self = .callUnhold
        case .callDtmf: self = .callDtmf
        case .ussd: self = .ussd
        default: return nil
        }
    }
}

/// What is known about an operation. Transport ACK, ACCEPTED, SUBMITTED, SENT_REPORTED and DELIVERY_REPORTED keep their
/// own meanings and are never shown as one "success" (MESSAGES.md §5.2).
public enum OperationPhase: Equatable, Sendable {
    /// Handed to the link; no answer yet.
    case sending
    case accepted
    case submitted
    case sentReported
    case deliveryReported
    case completed
    case failed(CommandIssue)
    case refused(CommandIssue)
    case outcomeUnknown
    /// This iPhone's deadline passed without (a final) answer. A later gateway update still applies.
    case noAnswer
    /// Not handed to the link (link down at the moment of sending). Never retried by itself.
    case notSent(CommandIssue)

    public var isFinal: Bool {
        switch self {
        case .deliveryReported, .completed, .failed, .refused, .notSent: return true
        default: return false
        }
    }

    /// The user-visible reason, when there is one.
    public var issue: CommandIssue? {
        switch self {
        case .failed(let i), .refused(let i), .notSent(let i): return i
        case .outcomeUnknown: return .outcomeUnknown
        case .noAnswer: return .noAnswer
        default: return nil
        }
    }
}

/// One operation the user started. The id is minted when the user acts and stored before it is sent.
public struct TrackedOperation: Equatable, Sendable {
    public let id: Data
    public let kind: CommandKind
    public let intent: OperationIntent?
    public internal(set) var phase: OperationPhase
    public internal(set) var revision: UInt32 = 0
    public internal(set) var duplicate = false
    /// Monotonic milliseconds (this iPhone) by which the first answer is due.
    public let answerDeadlineMs: UInt64
    /// By which a final answer is due.
    public let finalDeadlineMs: UInt64
    /// The session (counted by `sessionReady`) the command was sent in.
    public let session: UInt64
    public internal(set) var callRef: Data?
    public internal(set) var segmentCount: UInt32 = 0
    public internal(set) var segmentsSent: UInt32 = 0
    public internal(set) var segmentsDelivered: UInt32 = 0
    public internal(set) var segmentsFailed: UInt32 = 0
    /// The network's USSD answer, held in memory only; never logged.
    public internal(set) var ussdText: String?
    public internal(set) var ussdEnded: SCv1_UssdEndReason?
}

/// Where operations are kept before they are sent (spec §13 step 2). The app may persist them; tests use memory. The
/// client tells it what to drop, so a store never keeps more than the client (`CommandClient.maxOperations`, Unpair).
public protocol OperationStore: AnyObject {
    func save(_ operation: TrackedOperation)
    /// The client dropped operation [id] (settled, beyond its cap).
    func forget(_ id: Data)
    /// Unpair or a new pairing (`CommandClient.forgetPairing`): every operation goes.
    func forgetAll()
}

public final class MemoryOperationStore: OperationStore {
    public private(set) var saved: [TrackedOperation] = []
    public init() {}
    public func save(_ operation: TrackedOperation) { saved.append(operation) }
    public func forget(_ id: Data) { saved.removeAll { $0.id == id } }
    public func forgetAll() { saved.removeAll() }
}

/// Local deadlines (monotonic, this iPhone). PROPOSED; the gateway's own deadlines are shorter, so a correct gateway
/// always answers first.
public struct CommandDeadlines: Sendable {
    public var firstAnswerMs: UInt64 = 10_000
    public var smsFinalMs: UInt64 = 200_000
    public var dialFinalMs: UInt64 = 25_000
    public var callActionFinalMs: UInt64 = 15_000
    public var dtmfFinalMs: UInt64 = 5_000
    public var ussdFinalMs: UInt64 = 40_000
    /// `ttl_ms` of every command envelope: the gateway refuses the command after it (on its session clock).
    public var commandTtlMs: UInt32 = 10_000
    public init() {}
}

/// Sends one envelope body on the session: `LinkDriver.send(.control) { e in … }`. False when not sent.
public typealias CommandSender = (_ fill: (inout SCv1_Envelope) -> Void) -> Bool

/// The companion's catalogue client and its observable model.
///
/// Rules: a command is built only on an authenticated session that agreed minor >= 1 and only for a family the
/// gateway's latest `device_status.features` lists; each command gets a new random operation id, is stored before it
/// is sent and is **never sent again by this client** — not after a reconnect, a deadline or an error. A new attempt
/// is always a new user action with a new id (spec §13).
public final class CommandClient {
    /// Operations kept at most (`operations`, `order`, the store's copies, the debug bodies): they hold destinations,
    /// texts, dialled numbers, digits and USSD codes and answers. Beyond it the oldest final ones are dropped first, then
    /// the oldest past their final deadline (`dropSettled`); one still in flight is never dropped, so the client holds
    /// more only while more are in flight (each is past its final deadline by then at the latest).
    public static let maxOperations = 200

    public private(set) var operations: [Data: TrackedOperation] = [:]
    /// Operation ids, newest last.
    public private(set) var order: [Data] = []
    public private(set) var deviceStatus: SCv1_DeviceStatus?
    /// Live calls by `call_ref` (the gateway's observed state).
    public private(set) var calls: [Data: SCv1_CallState] = [:]
    /// `calls` holds this session's `call_snapshot` (the gateway sends one after READY, MESSAGES.md): false from READY
    /// and from a lost session until it arrives, so an empty `calls` then means "not known yet", not "no call".
    public private(set) var callsKnown = false
    public private(set) var missedCalls: [SCv1_MissedCall] = []
    /// The newest received messages (in memory only, never logged).
    public private(set) var recentMessages: [SCv1_SmsMessage] = []
    /// Datasets the companion should sync from its cursor (gap, restart, change, invalid cursor).
    public private(set) var needsSync: Set<SCv1_SyncDataset> = []
    public private(set) var cursors: [SCv1_SyncDataset: Data] = [:]
    public private(set) var lastError: CommandIssue?
    public private(set) var connected = false

    /// Called after every change of the model.
    public var onChange: (() -> Void)?

    /// Diagnostic lines for the run logs (`CMD …`): operation id prefixes, kinds, states, revisions, reasons and counts
    /// only. Never a number, a message text, a name, a digit or a USSD text (spec §23).
    public var onLog: ((String) -> Void)?

    private let nowMs: () -> UInt64
    private let random: (Int) -> Data
    private let store: OperationStore
    private let deadlines: CommandDeadlines
    private var send: CommandSender?
    private var minor: UInt32 = 0
    private var sessionCount: UInt64 = 0
    private var ready = false
    private var lastStatusRevision: UInt64 = 0
    private var lastEventSeq: UInt64?
    private var endedCalls: [Data] = []
    /// Sync requests in flight: message id → (dataset, explicit fetch).
    private var syncRequests: [Data: (SCv1_SyncDataset, Bool)] = [:]
    #if DEBUG
    /// The body of each command, kept only for the debug gateway tests below.
    private var bodies: [Data: SCv1_Envelope] = [:]
    #endif

    public init(nowMs: @escaping () -> UInt64, random: @escaping (Int) -> Data, store: OperationStore = MemoryOperationStore(),
                deadlines: CommandDeadlines = CommandDeadlines()) {
        self.nowMs = nowMs
        self.random = random
        self.store = store
        self.deadlines = deadlines
    }

    // MARK: Session

    /// READY: [send] is the session's sender. Nothing pending is sent again.
    public func sessionReady(minor: UInt32, authenticated: Bool, send: @escaping CommandSender) {
        self.minor = minor
        self.ready = true
        sessionCount += 1
        self.connected = authenticated && minor >= UInt32(CatalogueLimits.protocolMinor)
        self.send = connected ? send : nil
        lastStatusRevision = 0
        lastEventSeq = nil
        syncRequests.removeAll()
        callsKnown = false
        // A restart or reconnect may have hidden events: sync from the stored cursors (MESSAGES.md §5.3).
        if connected { needsSync = [.sms, .callLog, .contacts] }
        changed()
    }

    public func sessionEnded() {
        connected = false
        ready = false
        // The gateway sends a fresh call_snapshot after the next READY; calls of a lost session are not shown as live.
        calls.removeAll()
        callsKnown = false
        send = nil
        syncRequests.removeAll()
        changed()
    }

    // MARK: Commands

    public func sendSms(simRef: Data, to destination: String, body: String, deliveryReport: Bool = true) -> Result<Data, CommandIssue> {
        let number: String
        switch Self.destination(destination) {
        case .success(let n): number = n
        case .failure(let i): return .failure(i)
        }
        guard !body.isEmpty, body.unicodeScalars.count <= CatalogueLimits.maxSmsBodyChars else { return .failure(.invalidTarget) }
        var b = SCv1_SmsSend()
        b.simRef = simRef
        b.destination = number
        b.body = body
        b.requestDeliveryReport = deliveryReport
        return start(.smsSend, feature: .smsSend, final: deadlines.smsFinalMs) { $0.smsSend = b }
    }

    public func dial(simRef: Data, number: String) -> Result<Data, CommandIssue> {
        let n: String
        switch Self.destination(number) {
        case .success(let x): n = x
        case .failure(let i): return .failure(i)
        }
        var b = SCv1_CallDial()
        b.simRef = simRef
        b.number = n
        return start(.callDial, feature: .callDial, final: deadlines.dialFinalMs) { $0.callDial = b }
    }

    public func answer(callRef: Data) -> Result<Data, CommandIssue> { callAction(.answer, callRef: callRef) }
    public func reject(callRef: Data) -> Result<Data, CommandIssue> { callAction(.reject, callRef: callRef) }
    public func end(callRef: Data) -> Result<Data, CommandIssue> { callAction(.end, callRef: callRef) }
    public func hold(callRef: Data) -> Result<Data, CommandIssue> { callAction(.hold, callRef: callRef) }
    public func unhold(callRef: Data) -> Result<Data, CommandIssue> { callAction(.unhold, callRef: callRef) }

    /// One keypad digit per command; the digit is never logged.
    public func dtmf(callRef: Data, digit: Character) -> Result<Data, CommandIssue> {
        guard "0123456789*#".contains(digit) else { return .failure(.invalidDigit) }
        return callAction(.dtmf, callRef: callRef, digits: String(digit))
    }

    public func ussd(simRef: Data, code: String) -> Result<Data, CommandIssue> {
        guard code.range(of: #"^[*#][0-9*#]+#$"#, options: .regularExpression) != nil,
              code.count <= CatalogueLimits.maxUssdCodeChars else { return .failure(.invalidTarget) }
        var b = SCv1_UssdRequest()
        b.simRef = simRef
        b.code = code
        return start(.ussd, feature: .ussd, final: deadlines.ussdFinalMs) { $0.ussdRequest = b }
    }

    /// Asks for a fresh device_status and call_snapshot (not journaled).
    @discardableResult
    public func requestStatus() -> Bool {
        guard connected, let send else { return false }
        return send { $0.statusRequest = SCv1_StatusRequest() }
    }

    /// Asks for one page of [dataset] from the stored cursor (not journaled; answers are correlated).
    /// [sinceMs] (WS-I, additive): `min_timestamp_ms`, the gateway wall-clock time before which SMS and call-log rows
    /// are skipped (0 = no lower bound; contacts ignore it).
    @discardableResult
    public func requestSync(_ dataset: SCv1_SyncDataset, pageSize: UInt32 = 50, sinceMs: UInt64 = 0) -> Bool {
        requestSyncID(dataset, pageSize: pageSize, sinceMs: sinceMs) != nil
    }

    /// `requestSync`, returning the request's message id (its page or error carries it as correlation; WS-I: the sync
    /// window keeps the id of the one request whose empty answer it may judge); nil when nothing was sent.
    @discardableResult
    public func requestSyncID(_ dataset: SCv1_SyncDataset, pageSize: UInt32 = 50, sinceMs: UInt64 = 0) -> Data? {
        guard connected, let send else { return nil }
        let feature: SCv1_CatalogueFeature = dataset == .sms ? .smsSync : dataset == .callLog ? .callLogSync : .contactsSync
        guard serves(feature) else { return nil }
        var r = SCv1_SyncRequest()
        r.dataset = dataset
        r.cursor = cursors[dataset] ?? Data()
        r.pageSize = min(max(1, pageSize), UInt32(CatalogueLimits.maxPageItems))
        if dataset != .contacts { r.minTimestampMs = sinceMs }
        var id = Data()
        let ok = send { e in
            id = e.messageID
            e.syncRequest = r
        }
        guard ok else { return nil }
        syncRequests[id] = (dataset, false)
        return id
    }

    /// The dataset of the cursor sync request (`requestSync`) that an envelope correlated to [correlation] answers (its
    /// page or its `ErrorReport`), while that request is in flight; nil for anything else. Read-only (WS-I): the
    /// conversation store asks it before `receive`, which forgets the request, to tell an SMS page or a CURSOR_INVALID
    /// of the SMS sync from other answers.
    public func syncDataset(answering correlation: Data) -> SCv1_SyncDataset? {
        guard !correlation.isEmpty, let (dataset, fetch) = syncRequests[correlation], !fetch else { return nil }
        return dataset
    }

    /// Asks for the [dataset] rows whose gateway ids fall in [ranges] (`sync_request.fetch_ids`, MESSAGES.md §5.3
    /// "Explicit fetch"; already on the wire, additive client API, WS-I). No cursor is sent and the answer moves neither
    /// `cursors` nor `needsSync`: the cursor sync goes on as before. Returns the request's message id (its page or
    /// error carries it as correlation), nil when nothing was sent: no authenticated session, the gateway does not serve
    /// the dataset's sync, or the ranges break the catalogue rule (1 ≤ first ≤ last, ascending, not overlapping, at most
    /// `max_id_ranges`). Ids are capped at `Int64.max`: the gateway reads them as signed 64-bit row ids.
    @discardableResult
    public func requestFetch(_ dataset: SCv1_SyncDataset, ranges: [ClosedRange<UInt64>], pageSize: UInt32 = 50) -> Data? {
        guard connected, let send else { return nil }
        let feature: SCv1_CatalogueFeature = dataset == .sms ? .smsSync : dataset == .callLog ? .callLogSync : .contactsSync
        guard serves(feature), !ranges.isEmpty, ranges.count <= CatalogueLimits.maxIdRanges else { return nil }
        var prev: UInt64 = 0
        for r in ranges {
            guard r.lowerBound >= 1, r.lowerBound > prev, r.upperBound <= UInt64(Int64.max) else { return nil }
            prev = r.upperBound
        }
        var q = SCv1_SyncRequest()
        q.dataset = dataset
        q.pageSize = min(max(1, pageSize), UInt32(CatalogueLimits.maxPageItems))
        q.fetchIds = ranges.map { r in
            var x = SCv1_IdRange()
            x.first = r.lowerBound
            x.last = r.upperBound
            return x
        }
        var id = Data()
        let ok = send { e in
            id = e.messageID
            e.syncRequest = q
        }
        guard ok, !id.isEmpty else { return nil }
        syncRequests[id] = (dataset, true)
        return id
    }

    /// The dataset of the explicit fetch (`requestFetch`) that an envelope correlated to [correlation] answers, while
    /// that request is in flight; nil for anything else (a cursor sync answer included).
    public func fetchDataset(answering correlation: Data) -> SCv1_SyncDataset? {
        guard !correlation.isEmpty, let (dataset, fetch) = syncRequests[correlation], fetch else { return nil }
        return dataset
    }

    /// How many sessions reached READY in this client's life (1 for the first): tells one session from the next.
    public var sessionNumber: UInt64 { sessionCount }

    private func callAction(_ action: SCv1_CallAction, callRef: Data, digits: String = "") -> Result<Data, CommandIssue> {
        guard let call = calls[callRef] else { return .failure(.callNotFound) }
        guard call.supportedActions.contains(action) else { return .failure(.actionNotOffered) }
        var b = SCv1_CallCommand()
        b.callRef = callRef
        b.action = action
        b.dtmfDigits = digits
        b.expectedRevision = call.revision
        let kind: CommandKind
        let final: UInt64
        switch action {
        case .answer: kind = .callAnswer; final = deadlines.callActionFinalMs
        case .reject: kind = .callReject; final = deadlines.callActionFinalMs
        case .end: kind = .callEnd; final = deadlines.callActionFinalMs
        case .hold: kind = .callHold; final = deadlines.callActionFinalMs
        case .unhold: kind = .callUnhold; final = deadlines.callActionFinalMs
        default: kind = .callDtmf; final = deadlines.dtmfFinalMs
        }
        return start(kind, feature: .callControl, final: final, callRef: callRef) { $0.callCommand = b }
    }

    /// The destination charset of the catalogue (`^\+?[0-9]{1,20}$`) after removing spaces and dashes the user typed.
    /// Star/hash strings are service codes: they go through USSD only, never as a number to dial or text.
    static func destination(_ typed: String) -> Result<String, CommandIssue> {
        let n = typed.filter { $0 != " " && $0 != "-" }
        if n.contains("*") || n.contains("#") { return .failure(.serviceCodeRefused) }
        guard n.range(of: #"^\+?[0-9]{1,20}$"#, options: .regularExpression) != nil else { return .failure(.invalidNumber) }
        return .success(n)
    }

    private func serves(_ f: SCv1_CatalogueFeature) -> Bool { deviceStatus?.features.contains(f) == true }

    private func start(_ kind: CommandKind, feature: SCv1_CatalogueFeature, final: UInt64, callRef: Data? = nil,
                       body: (inout SCv1_Envelope) -> Void) -> Result<Data, CommandIssue> {
        guard connected, let send else {
            return .failure(ready && minor < UInt32(CatalogueLimits.protocolMinor) ? .protocolTooOld : .notConnected)
        }
        guard serves(feature) else { return .failure(.featureNotServed) }
        dropSettled(keeping: Self.maxOperations - 1) // room for this one
        let id = random(16)
        var e = SCv1_Envelope()
        e.operationID = id
        body(&e)
        let now = nowMs()
        var op = TrackedOperation(id: id, kind: kind, intent: OperationIntent.of(e), phase: .sending,
                                  answerDeadlineMs: now + deadlines.firstAnswerMs, finalDeadlineMs: now + final,
                                  session: sessionCount)
        op.callRef = callRef
        operations[id] = op
        order.append(id)
        store.save(op) // before it leaves this phone (spec §13 step 2)
        #if DEBUG
        bodies[id] = e
        #endif
        let ttl = deadlines.commandTtlMs
        let ok = send { env in
            env.operationID = id
            env.ttlMs = ttl
            body(&env)
        }
        if !ok { operations[id]?.phase = .notSent(.notConnected) }
        log(id)
        changed()
        return .success(id)
    }

    #if DEBUG
    // MARK: Debug gateway tests (SIM-CONTROL-1 cases X1, X2; debug builds only)

    /// X1: sends operation [id] AGAIN with the same id and intent, to check that the gateway does not execute it twice.
    /// The only path in this client that repeats an operation; a person triggers it on the development screen.
    @discardableResult
    public func debugResendSameOperation(_ id: Data) -> Bool {
        guard connected, let send, let saved = bodies[id] else { return false }
        let ttl = deadlines.commandTtlMs
        let ok = send { env in
            env.operationID = id
            env.ttlMs = ttl
            env.body = saved.body
        }
        onLog?("CMD debug resend op=\(Self.prefix(id)) sent=\(ok)")
        return ok
    }

    /// X2: an SMS command stamped as sent at the session's start (`sent_session_ms` = 1) with a 1 s ttl, so a gateway
    /// that checks freshness refuses it (COMMAND_EXPIRED) once the session is older than its horizon.
    public func debugStaleSms(simRef: Data, to destination: String, body: String) -> Result<Data, CommandIssue> {
        guard case .success(let number) = Self.destination(destination) else { return .failure(.invalidNumber) }
        var b = SCv1_SmsSend()
        b.simRef = simRef
        b.destination = number
        b.body = body
        b.requestDeliveryReport = true
        let result = start(.smsSend, feature: .smsSend, final: deadlines.smsFinalMs) { e in
            e.smsSend = b
            e.sentSessionMs = 1
            e.ttlMs = 1_000
        }
        return result
    }
    #endif

    static func prefix(_ id: Data) -> String { id.prefix(4).map { String(format: "%02x", $0) }.joined() }

    // MARK: Bounds and wipe (PRIVACY_DATA_MAP RC3)

    /// Drops the oldest operations that need not be kept until at most [limit] are left, or none is left to drop: first
    /// final ones (nothing changes them any more), then, only while still above [limit], those past their final deadline.
    /// A late answer to one of those still applies while it is kept (`OperationPhase.noAnswer`: an SMS's delivery report
    /// can come long after its deadline when the recipient's phone was off); once dropped, it is ignored. One within its
    /// final deadline (in flight) is never dropped.
    private func dropSettled(keeping limit: Int) {
        var excess = order.count - limit
        guard excess > 0 else { return }
        let now = nowMs()
        var drop = Set<Data>()
        for pass in 0..<2 {
            for id in order where excess > 0 && !drop.contains(id) {
                if let op = operations[id] {
                    let droppable = pass == 0 ? op.phase.isFinal : now >= op.finalDeadlineMs // past its final deadline
                    if !droppable { continue }
                }
                drop.insert(id)
                excess -= 1
            }
        }
        guard !drop.isEmpty else { return }
        order.removeAll { drop.contains($0) }
        for id in drop {
            operations[id] = nil
            store.forget(id)
            #if DEBUG
            bodies[id] = nil
            #endif
        }
    }

    /// Unpair, or a new pairing committed (`PhoneCenter.clear()`): everything this client holds about the earlier
    /// pairing's phone goes: operations (destinations, texts, dialled numbers, digits, USSD codes and answers), the
    /// store's copies, the debug bodies, the recent messages, the missed calls, the sync cursors (the gateway's cursor
    /// carries its epoch's prefix and its last row ids: never sent to the next pairing's gateway), the sync requests in
    /// flight (a late answer sets no cursor again), the event sequence and the last `deviceStatus` (SIM labels, operator
    /// names, features: nothing is served until the next session's status). No session of the stored pairing runs at
    /// these points (Unpair closes it; a pairing commits before its READY), and the next one syncs from the start anyway.
    public func forgetPairing() {
        operations.removeAll()
        order.removeAll()
        store.forgetAll()
        #if DEBUG
        bodies.removeAll()
        #endif
        recentMessages.removeAll()
        missedCalls.removeAll()
        cursors.removeAll()
        syncRequests = [:] // a late answer of the earlier pairing sets no cursor
        lastEventSeq = nil
        deviceStatus = nil
        lastStatusRevision = 0
        changed()
    }

    private func log(_ id: Data) {
        guard let op = operations[id], let onLog else { return }
        onLog("CMD op=\(Self.prefix(id)) kind=\(op.kind.rawValue) phase=\(Self.name(op.phase)) rev=\(op.revision)"
              + " dup=\(op.duplicate) issue=\(op.phase.issue?.rawValue ?? "-")")
    }

    static func name(_ p: OperationPhase) -> String {
        switch p {
        case .sending: return "sending"
        case .accepted: return "accepted"
        case .submitted: return "submitted"
        case .sentReported: return "sent_reported"
        case .deliveryReported: return "delivery_reported"
        case .completed: return "completed"
        case .failed: return "failed"
        case .refused: return "refused"
        case .outcomeUnknown: return "outcome_unknown"
        case .noAnswer: return "no_answer"
        case .notSent: return "not_sent"
        }
    }

    // MARK: Use of the session (session renewal, LINK.md 5.1, DECISIONS D19 item 4)

    /// How many things use the session now: every live call (ringing, connecting, active, held: until ENDED or the
    /// session is lost) and every command of this session still waiting for its result within its own final deadline
    /// (SMS until its delivery report or deadline). The app's renewal policy renews only while this is 0, so a key
    /// change never cuts a call, its control or a pending operation. Computed from the model, so a result, an error,
    /// a deadline or the loss of the session releases it on every path; nothing has to be "ended" by hand.
    public var inUse: Int {
        guard connected else { return 0 }
        let now = nowMs()
        let ops = operations.values.filter { op in
            guard op.session == sessionCount, now < op.finalDeadlineMs else { return false }
            switch op.phase {
            case .sending, .accepted, .submitted, .sentReported: return true
            default: return false
            }
        }.count
        return calls.count + ops
    }

    // MARK: Deadlines

    /// Applies this iPhone's deadlines; call periodically. Never sends anything.
    public func tick() {
        let now = nowMs()
        var any = false
        for (id, op) in operations {
            switch op.phase {
            case .sending where now >= op.answerDeadlineMs,
                 .accepted where now >= op.finalDeadlineMs,
                 .submitted where now >= op.finalDeadlineMs:
                operations[id]?.phase = .noAnswer
                any = true
                log(id)
            default: break
            }
        }
        if any { changed() }
    }

    // MARK: Inbound

    /// Applies a gateway envelope to the model; true when it was a catalogue answer or event this client handles.
    @discardableResult
    public func receive(_ e: SCv1_Envelope) -> Bool {
        switch e.body {
        case .operationUpdate(let u)?: apply(u)
        case .error(let r)?: apply(r, correlation: e.correlationID)
        case .deviceStatus(let s)?:
            if s.revision == 0 || s.revision > lastStatusRevision {
                lastStatusRevision = s.revision
                deviceStatus = s
                onLog?("CMD status sims=\(s.sims.count) features=\(s.features.map { $0.rawValue }.sorted()) roles=\(s.rolesHeld.count)")
            }
        case .callSnapshot(let s)?:
            var next: [Data: SCv1_CallState] = [:]
            for c in s.calls where !endedCalls.contains(c.callRef) {
                if let old = calls[c.callRef], old.revision > c.revision { next[c.callRef] = old } else { next[c.callRef] = c }
            }
            calls = next
            callsKnown = true
        case .callState(let c)?: apply(c)
        case .missedCall(let m)?:
            onLog?("CMD missed ref=\(Self.prefix(m.callRef))")
            missedCalls.append(m)
            if missedCalls.count > 20 { missedCalls.removeFirst(missedCalls.count - 20) }
        case .smsEvent(let ev)?:
            guard sequence(ev.eventSeq) else { return true }
            onLog?("CMD sms_event seq=\(ev.eventSeq) kind=\(ev.kind)")
            if ev.kind == .received || ev.kind == .changed {
                recentMessages.append(ev.message)
                if recentMessages.count > 20 { recentMessages.removeFirst(recentMessages.count - 20) }
            } else {
                recentMessages.removeAll { $0.id == ev.removedID }
            }
        case .datasetChanged(let d)?:
            guard sequence(d.eventSeq) else { return true }
            if d.dataset == .sms || d.dataset == .callLog || d.dataset == .contacts { needsSync.insert(d.dataset) }
        case .smsPage(let p)?: page(e.correlationID, cursor: p.nextCursor, more: p.hasMore_p)
        case .callLogPage(let p)?: page(e.correlationID, cursor: p.nextCursor, more: p.hasMore_p)
        case .contactsPage(let p)?: page(e.correlationID, cursor: p.nextCursor, more: p.hasMore_p)
        case .ussdResponse(let r)?: operations[r.operationID]?.ussdText = r.text
        case .ussdSessionEnded(let s)?: operations[s.operationID]?.ussdEnded = s.reason
        default: return false
        }
        changed()
        return true
    }

    /// Event sequence: duplicates are dropped; a gap makes the companion sync (MESSAGES.md §5.3).
    private func sequence(_ seq: UInt64) -> Bool {
        if let last = lastEventSeq {
            if seq <= last { return false }
            if seq != last + 1 { needsSync.formUnion([.sms, .callLog, .contacts]) }
        }
        lastEventSeq = seq
        return true
    }

    private func page(_ correlation: Data, cursor: Data, more: Bool) {
        guard let (dataset, fetch) = syncRequests.removeValue(forKey: correlation) else { return }
        guard !fetch else { return } // an explicit fetch: its caller pages it; the cursor sync is not touched
        cursors[dataset] = cursor
        if more { needsSync.insert(dataset) } else { needsSync.remove(dataset) }
    }

    private func apply(_ u: SCv1_OperationUpdate) {
        guard var op = operations[u.operationID] else { return }
        if u.revision <= op.revision { // stale: dropped; a duplicate answer only marks the operation
            if u.duplicate && !op.duplicate {
                operations[u.operationID]?.duplicate = true
                log(u.operationID)
            }
            return
        }
        op.revision = u.revision
        op.duplicate = op.duplicate || u.duplicate
        if !u.callRef.isEmpty { op.callRef = u.callRef }
        op.segmentCount = u.segmentCount
        op.segmentsSent = u.segmentsSent
        op.segmentsDelivered = u.segmentsDelivered
        op.segmentsFailed = u.segmentsFailed
        switch u.state {
        case .accepted: op.phase = .accepted
        case .submitted: op.phase = .submitted
        case .sentReported: op.phase = .sentReported
        case .deliveryReported: op.phase = .deliveryReported
        case .completed: op.phase = .completed
        case .failed: op.phase = .failed(CommandIssue.from(u.errorCode))
        case .refused: op.phase = .refused(CommandIssue.from(u.errorCode))
        // OUTCOME_UNKNOWN and any state this build does not know: never success, never resubmitted.
        default: op.phase = .outcomeUnknown
        }
        operations[u.operationID] = op
        log(u.operationID)
    }

    private func apply(_ r: SCv1_ErrorReport, correlation: Data) {
        let issue = CommandIssue.from(r.code)
        lastError = issue
        if !r.operationID.isEmpty, var op = operations[r.operationID] {
            // Only an operation without any answer yet takes the error as its outcome; a recorded state stays.
            if op.revision == 0 {
                op.phase = .refused(issue)
                operations[r.operationID] = op
            }
            onLog?("CMD error op=\(Self.prefix(r.operationID)) issue=\(issue.rawValue)")
            return
        }
        if let (dataset, fetch) = syncRequests.removeValue(forKey: correlation), !fetch, r.code == .cursorInvalid {
            cursors[dataset] = nil // restart from the beginning and reconcile (no silent gap)
            needsSync.insert(dataset)
        }
    }

    private func apply(_ c: SCv1_CallState) {
        if endedCalls.contains(c.callRef) { return } // after ENDED, later events for the ref are dropped
        if let old = calls[c.callRef], old.revision >= c.revision { return }
        onLog?("CMD call ref=\(Self.prefix(c.callRef)) status=\(c.status) rev=\(c.revision) actions=\(c.supportedActions.count)")
        if c.status == .ended {
            calls[c.callRef] = nil
            endedCalls.append(c.callRef)
            if endedCalls.count > 64 { endedCalls.removeFirst(endedCalls.count - 64) }
        } else {
            calls[c.callRef] = c
        }
    }

    private func changed() { onChange?() }
}

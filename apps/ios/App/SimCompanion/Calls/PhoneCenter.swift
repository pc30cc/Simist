import Foundation
import Observation
import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol

/// The iPhone's calls and messages (WS-I): glue between the command client (WS-C), the conversation store, the
/// CallKit plan, local notifications and sync pacing. The decisions live in SimCompanionPhone (host-tested); this
/// class only wires them. `LinkSessionModel` hands it every gateway envelope before the client and tells it when the
/// client's model changed.
@MainActor
@Observable
final class PhoneCenter {
    @ObservationIgnored let commands: CommandClient
    @ObservationIgnored let store = ConversationStore()
    @ObservationIgnored private var planner = CallKitPlanner()
    @ObservationIgnored private var pacer = SyncPacer()
    @ObservationIgnored private let callKit = CallController()
    @ObservationIgnored private let notifier = LocalNotifier()
    /// Diagnostic lines: kinds, states and counts only (never a number, a text or a digit).
    @ObservationIgnored var onLog: ((String) -> Void)?
    @ObservationIgnored private var wasConnected = false
    @ObservationIgnored private var applying = false
    @ObservationIgnored private var again = false

    /// Changes whenever the store or the client changed, so SwiftUI redraws.
    private(set) var version = 0
    /// The last local refusal or failure of an action started on these screens (shown once).
    var lastIssue: CommandIssue?

    init(commands: CommandClient) {
        self.commands = commands
        callKit.onAction = { [weak self] action, uuid in self?.perform(action, uuid) ?? false }
        callKit.startCall = { [weak self] uuid, number in self?.placeCall(uuid, number) ?? false }
        callKit.onLog = { [weak self] l in self?.onLog?(l) }
        notifier.onLog = { [weak self] l in self?.onLog?(l) }
    }

    var language: CommandLanguage { Locale.current.language.languageCode?.identifier == "fa" ? .fa : .en }

    // MARK: From LinkSessionModel

    /// A gateway envelope, before the command client applies it.
    func observe(_ e: SCv1_Envelope) {
        let authenticated = commands.connected
        switch e.body {
        case .callState(let c)? where authenticated && c.status == .ended:
            planner.noteEnded(c.callRef, cause: c.endCause) // the client drops ENDED states; keep the cause for CallKit
        case .smsPage?: pacer.answered(.sms)
        case .callLogPage?: pacer.answered(.callLog)
        default: break
        }
        let notices = store.observe(e, authenticated: authenticated)
        for n in notices { notifier.post(n) }
        switch e.body {
        case .smsPage?, .smsEvent?, .callLogPage?, .missedCall?: version += 1
        default: break
        }
    }

    /// The command client's model changed (also on session READY and loss).
    func commandsChanged() {
        if applying { again = true; return } // a command sent below changes the client again: handled in this loop
        applying = true
        defer { applying = false }
        repeat {
            again = false
            version += 1
            let connected = commands.connected
            if connected != wasConnected {
                wasConnected = connected
                pacer.reset()
                onLog?("PHONE session connected=\(connected)")
            }
            let steps = connected
                ? planner.update(calls: commands.calls, dialPhase: { [commands] in commands.operations[$0]?.phase })
                : planner.sessionLost()
            callKit.apply(steps) { [weak self] req in _ = self?.send(req) }
            if connected { syncIfDue() }
        } while again
    }

    /// Unpair: everything this iPhone held about the Android phone's messages and calls goes.
    func clear() {
        store.clear()
        version += 1
    }

    // MARK: Screens

    func screenOpened() { notifier.requestAuthorization() }

    var sims: [SCv1_SimStatus] { commands.deviceStatus?.sims ?? [] }

    func serves(_ f: SCv1_CatalogueFeature) -> Bool { commands.deviceStatus?.features.contains(f) == true }

    /// The SIM for the call placed by the next `CXStartCallAction` (chosen on the dialer).
    @ObservationIgnored private var nextCallSim: Data?

    /// Dial from the app: checked here, then placed through CallKit (`placeCall`).
    func dial(_ typed: String, sim: Data?) {
        switch NumberShape.of(typed) {
        case .dialable(let n):
            guard commands.connected else { lastIssue = .notConnected; return }
            guard serves(.callDial) else { lastIssue = .featureNotServed; return }
            guard let simRef = sim ?? SimChoice.preferred(sims, for: .calls)?.simRef else { lastIssue = .simUnavailable; return }
            nextCallSim = simRef
            lastIssue = nil
            callKit.startOutgoing(number: n)
        case .serviceCode, .invalidServiceCode: lastIssue = .serviceCodeRefused
        case .empty, .invalid: lastIssue = .invalidNumber
        }
    }

    private func placeCall(_ uuid: UUID, _ number: String) -> Bool {
        guard let simRef = nextCallSim ?? SimChoice.preferred(sims, for: .calls)?.simRef else {
            lastIssue = .simUnavailable
            return false
        }
        nextCallSim = nil
        switch commands.dial(simRef: simRef, number: number) {
        case .success(let op):
            planner.outgoingStarted(uuid, operation: op)
            onLog?("PHONE dial started")
            return true
        case .failure(let issue):
            lastIssue = issue
            return false
        }
    }

    /// An action on the in-call screen: through CallKit when CallKit shows the call, else straight to the gateway.
    func act(_ action: CallUserAction, callRef: Data) {
        if let uuid = planner.uuid(for: callRef) {
            callKit.requestAction(action, uuid: uuid)
            return
        }
        let result: Result<Data, CommandIssue>
        switch action {
        case .answer: result = commands.answer(callRef: callRef)
        case .end:
            let ringing = commands.calls[callRef]?.status == .ringingIn
            result = ringing ? commands.reject(callRef: callRef) : commands.end(callRef: callRef)
        case .setHeld(let held): result = held ? commands.hold(callRef: callRef) : commands.unhold(callRef: callRef)
        case .dtmf(let digits):
            guard let d = digits.first, digits.count == 1 else { lastIssue = .invalidDigit; return }
            result = commands.dtmf(callRef: callRef, digit: d)
        }
        if case .failure(let i) = result { lastIssue = i } else { lastIssue = nil }
    }

    private func perform(_ action: CallUserAction, _ uuid: UUID) -> Bool {
        switch planner.userAction(action, uuid: uuid) {
        case .send(let requests):
            for r in requests {
                if case .failure(let issue) = send(r) {
                    lastIssue = issue
                    planner.actionFailed(action, uuid: uuid)
                    return false
                }
            }
            return true
        case .fulfill, .fulfillAndDefer:
            return true
        case .fail:
            return false
        }
    }

    private func send(_ r: CallCommandRequest) -> Result<Data, CommandIssue> {
        switch r {
        case .answer(let ref): return commands.answer(callRef: ref)
        case .reject(let ref): return commands.reject(callRef: ref)
        case .end(let ref): return commands.end(callRef: ref)
        case .hold(let ref): return commands.hold(callRef: ref)
        case .unhold(let ref): return commands.unhold(callRef: ref)
        case .dtmf(let ref, let digit): return commands.dtmf(callRef: ref, digit: digit)
        }
    }

    /// One SMS per tap; the client gives it a new operation id and never resends it.
    func sendMessage(to address: String, body typed: String, sim: Data?) -> Bool {
        guard let body = MessageText.sendable(typed) else { lastIssue = .invalidTarget; return false }
        let n: String
        switch NumberShape.of(address) {
        case .dialable(let d): n = d
        case .serviceCode, .invalidServiceCode: lastIssue = .serviceCodeRefused; return false
        case .empty, .invalid: lastIssue = .invalidNumber; return false
        }
        guard let simRef = sim ?? SimChoice.preferred(sims, for: .sms)?.simRef else { lastIssue = .simUnavailable; return false }
        switch commands.sendSms(simRef: simRef, to: n, body: body) {
        case .success(let op):
            let now = UInt64(Date().timeIntervalSince1970 * 1000)
            store.addOutgoing(OutgoingMessage(operationID: op, address: n, body: body, createdMs: now))
            lastIssue = nil
            version += 1
            return true
        case .failure(let issue):
            lastIssue = issue
            return false
        }
    }

    func ussd(_ code: String, sim: Data?) -> Data? {
        guard case .serviceCode(let c) = NumberShape.of(code) else { lastIssue = .invalidTarget; return nil }
        guard let simRef = sim ?? SimChoice.preferred(sims, for: .calls)?.simRef else { lastIssue = .simUnavailable; return nil }
        switch commands.ussd(simRef: simRef, code: c) {
        case .success(let op):
            lastIssue = nil
            return op
        case .failure(let issue):
            lastIssue = issue
            return nil
        }
    }

    // MARK: Sync

    /// The person asked for older history.
    func loadMore(_ d: SCv1_SyncDataset) {
        pacer.allowMore(d)
        syncIfDue()
    }

    func reachedHistoryCap(_ d: SCv1_SyncDataset) -> Bool { pacer.reachedCap(d) }

    private func syncIfDue() {
        let now = DispatchTime.now().uptimeNanoseconds / 1_000_000
        let features = Set(commands.deviceStatus?.features ?? [])
        let due = pacer.due(needs: commands.needsSync, wanted: [.sms, .callLog], nowMs: now) { d in
            features.contains(d == .sms ? .smsSync : .callLogSync)
        }
        for d in due where !commands.requestSync(d) { pacer.notSent(d) }
    }
}

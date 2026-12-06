import Foundation
import Observation
import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import UIKit

/// One line of the USSD conversation (Tether's UssdSheet design): the code this iPhone sent, or the network's answer
/// (or why there is none). Memory only, never logged.
struct UssdLine: Identifiable, Equatable {
    let id = UUID()
    let fromMe: Bool
    let text: String
    var failed = false
    var rightToLeft: Bool { MessageText.isRightToLeft(text) }
}

/// The iPhone's calls and messages (WS-I): glue between the command client (WS-C), the conversation store, the
/// CallKit plan, local notifications and sync pacing. The decisions live in SimCompanionPhone (host-tested); this
/// class only wires them. `LinkSessionModel` hands it every gateway envelope before the client and tells it when the
/// client's model changed. Calls follow D22 (ADR-0010 Recommendation A): switch 1 off, a call rings as a notification;
/// on, it rings on the system call screen for the ring only and continues on the app's own call screen.
@MainActor
@Observable
final class PhoneCenter {
    @ObservationIgnored let commands: CommandClient
    /// The SMS notice mark (gateway ids only) is kept in a file so that a relaunch's sync can still notify a message
    /// whose event was lost (MESSAGES.md §5.3, companion behaviour); everything else in the store is memory only.
    @ObservationIgnored let store = ConversationStore(noticeMarks: SmsNoticeMarkFile.applicationSupport())
    /// The D22 call switches (UserDefaults; PRIVACY_DATA_MAP C3).
    @ObservationIgnored private let integrations: IntegrationSettings
    @ObservationIgnored private var planner: CallKitPlanner
    @ObservationIgnored private var pacer = SyncPacer()
    @ObservationIgnored private let callKit: CallController
    /// The call's audio over the MEDIA channel (WS-G); held here, CallKit's `audio` hook is weak.
    @ObservationIgnored let media = MediaCallAudio()
    @ObservationIgnored private let notifier = LocalNotifier()
    /// Diagnostic lines: kinds, states and counts only (never a number, a text, a name or a digit).
    @ObservationIgnored var onLog: ((String) -> Void)?
    @ObservationIgnored private var wasConnected = false
    @ObservationIgnored private var applying = false
    @ObservationIgnored private var again = false
    /// Inside `commands.dial`: the client reports its change before the plan knows the dial; it is applied right after.
    @ObservationIgnored private var holdingChanges = false
    @ObservationIgnored private var callTick: Task<Void, Never>?

    /// Changes whenever the store or the client changed, so SwiftUI redraws.
    private(set) var version = 0
    /// The last local refusal or failure of an action started on these screens (shown once).
    var lastIssue: CommandIssue?
    /// The call the full-screen call view shows (Tether's call screen), and whether it is up.
    var screenCall: Data?
    var showCallScreen = false
    /// A call dialled here that has no `call_ref` yet: the call screen shows "calling…" for this number.
    private(set) var dialingNumber: String?
    /// The USSD conversation of this app session: the newest `maxUssdLines` lines (PRIVACY_DATA_MAP RC4).
    private(set) var ussdLines: [UssdLine] = []
    static let maxUssdLines = 100
    /// USSD operations whose answer is not shown yet (one is dropped once its line is shown or the client let it go).
    @ObservationIgnored private var ussdOps: [Data] = []
    var showUssd = false
    /// A call started from the Phone app (`INStartCallIntent`) waiting for the person to confirm the SIM: its number
    /// (memory only, never logged).
    private(set) var phoneAppCall: String?

    /// D22 switch 1: incoming calls ring on the iPhone's call screen (CallKit) for the ring only. Off unless the person
    /// turns it on (here, or when setup offers it once). A change applies to calls that ring after it.
    var systemCallScreen: Bool {
        get { _ = version; return integrations.systemCallScreen }
        set {
            integrations.systemCallScreen = newValue
            switchesChanged()
        }
    }

    /// D22 switch 2: "Show calls in the Phone app" (CallKit Recents), off unless the person turns it on, and in effect only
    /// while switch 1 is on (PRIVACY_DATA_MAP C3, C16).
    var callsInPhoneRecents: Bool {
        get { _ = version; return integrations.phoneRecents }
        set {
            integrations.phoneRecents = newValue
            switchesChanged()
        }
    }

    /// Calls started from the Phone app's Recents or a contact card are handled (switches 1 and 2 on).
    var callsFromPhoneApp: Bool { integrations.callsFromPhoneApp }

    /// NF-1 (e): false once CallKit refused this app with `missingVoIPBackgroundMode`; switch 1 then shows "Not
    /// available" and calls ring as notifications (no `voip` mode is ever added, ADR-0010). Learnt again after a relaunch.
    var systemCallScreenAvailable: Bool {
        _ = version
        return !planner.callKitUnavailable
    }

    /// ADR-0010 Amendment 1: a call's audio can run on this iPhone. Only a debug build launched with `-sc_lab_media YES`
    /// (a lab gateway with a MEDIA port, LAB-001) says so; every other build is ring only. Read from the launch
    /// arguments, never stored.
    static var labMediaRoute: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "sc_lab_media")
        #else
        return false
        #endif
    }

    private func switchesChanged() {
        planner.policy = integrations.callKitPolicy(mediaRoute: Self.labMediaRoute)
        callKit.applyRecentsSetting(integrations.phoneRecents)
        version += 1
        onLog?("PHONE switches system_call_screen=\(integrations.systemCallScreen) recents=\(integrations.phoneRecents)")
    }

    /// The cursor sync's 90-day window (`SyncWindow`, WS-I §8.11): SMS keep it until a page brings a row; the call log
    /// as before (only without a stored cursor; "Load older calls" asks for everything).
    @ObservationIgnored private var window = SyncWindow()

    init(commands: CommandClient) {
        self.commands = commands
        // Before anything reads a switch: the value of builds before D22 goes and never counts as consent (C3).
        let settings = IntegrationSettings(store: UserDefaults.standard)
        settings.removeLegacyValues()
        integrations = settings
        planner = CallKitPlanner(policy: settings.callKitPolicy(mediaRoute: Self.labMediaRoute))
        callKit = CallController(recents: settings.phoneRecents)
        callKit.onAction = { [weak self] action, uuid in self?.perform(action, uuid) ?? false }
        callKit.onAnswered = { [weak self] uuid in self?.answered(uuid) }
        callKit.onReportRefused = { [weak self] uuid, refusal in self?.reportRefused(uuid, refusal) }
        callKit.onActionRefused = { [weak self] action, uuid in self?.screenActionRefused(action, uuid) }
        callKit.onCallKitUnavailable = { [weak self] in
            self?.planner.markCallKitUnavailable()
            self?.commandsChanged()
        }
        callKit.startCall = { [weak self] uuid, number in self?.placeCall(uuid, number) ?? false }
        callKit.onStartRefused = { [weak self] _, number in self?.dialWithoutCallKit(number) }
        callKit.mediaRoute = { Self.labMediaRoute }
        callKit.onReset = { [weak self] in
            self?.planner.callKitReset()
            self?.commandsChanged()
        }
        callKit.onMirrorFailed = { [weak self] uuid in self?.planner.mirrorFailed(uuid) }
        callKit.hasCalls = { [weak self] in self?.planner.hasCalls ?? false }
        callKit.onLog = { [weak self] l in self?.onLog?(l) }
        callKit.audio = media
        media.onLog = { [weak self] l in
            self?.onLog?(l)
            self?.mediaLine(l)
        }
        notifier.onLog = { [weak self] l in self?.onLog?(l) }
        // A tap on a call notification opens the app's call screen.
        NotificationCenter.default.addObserver(forName: CallNoticeTap.name, object: nil, queue: .main) { [weak self] n in
            let ref = n.userInfo?[CallNoticeTap.callRefKey] as? String
            MainActor.assumeIsolated { self?.openCall(hex: ref) }
        }
    }

    var language: CommandLanguage { Locale.current.language.languageCode?.identifier == "fa" ? .fa : .en }

    /// The country whose national number plan formats numbers: the iPhone's region (the protocol does not carry the
    /// SIM's country; Tether used the SIM's).
    var region: String? { Locale.current.region?.identifier.lowercased() }

    // MARK: Names

    func name(for number: String) -> String? { store.name(for: number) }

    /// A contact's name, else the number formatted for reading, else "unknown"/"withheld".
    func displayName(_ number: String, presentation: SCv1_NumberPresentation = .allowed) -> String {
        if presentation == .allowed, !number.isEmpty {
            return name(for: number) ?? PhoneFormat.display(number, region: region)
        }
        return presentation == .restricted ? String(localized: "calls.withheld_number") : String(localized: "calls.unknown_number")
    }

    func formatted(_ number: String) -> String { PhoneFormat.format(number, region: region) }

    /// The SIM's name, only when the Android phone has more than one (Tether: "Sara · Work").
    func simName(_ simRef: Data) -> String? {
        guard sims.count > 1, !simRef.isEmpty, let i = sims.firstIndex(where: { $0.simRef == simRef }) else { return nil }
        return CallLabels.simName(sims[i], index: i)
    }

    private func callerName(_ number: String, simRef: Data) -> String {
        [displayName(number, presentation: number.isEmpty ? .unknown : .allowed), simName(simRef)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: From LinkSessionModel

    /// A gateway envelope, before the command client applies it.
    func observe(_ e: SCv1_Envelope) {
        let authenticated = commands.connected
        window.observe(e, client: commands) // before the client: which cursor request a page answers
        switch e.body {
        case .callState(let c)? where authenticated && c.status == .ended:
            planner.noteEnded(c.callRef, cause: c.endCause) // the client drops ENDED states; keep the cause for CallKit
        case .smsPage? where commands.fetchDataset(answering: e.correlationID) == nil: pacer.answered(.sms) // not a gap fetch page
        case .callLogPage?: pacer.answered(.callLog)
        case .contactsPage?: pacer.answered(.contacts)
        // A cursor refused (CURSOR_INVALID; also the earlier pairing's cursor at a new one): the client starts that dataset
        // again from an empty cursor. Asked again at once, not after the pacer's time-out, which nothing may come to
        // check on a quiet link (WS-I §8.13). Other errors keep the time-out: the same request would only be refused again.
        case .error(let r)? where r.code == .cursorInvalid:
            if let d = commands.syncDataset(answering: e.correlationID) { pacer.answered(d) }
        default: break
        }
        // The store asks the client which of its sync requests a page or an error answers: before the client forgets it.
        let notices = store.observe(e, client: commands)
        for n in notices { notifier.post(n, title: title(for: n)) }
        if case .smsPage? = e.body, !notices.isEmpty { onLog?("PHONE sms sync notices=\(notices.count)") }
        switch e.body {
        case .smsPage?, .smsEvent?, .callLogPage?, .contactsPage?, .missedCall?: version += 1
        default: break
        }
    }

    private func title(for n: PhoneNotice) -> String {
        switch n {
        case .message(_, let address, _):
            return address.isEmpty ? String(localized: "messages.notification.unknown_sender") : displayName(address)
        case .messageSummary:
            return String(localized: "messages.notification.more_title")
        case .missedCall(_, let number):
            return displayName(number, presentation: number.isEmpty ? .unknown : .allowed)
        }
    }

    /// The command client's model changed (also on session READY and loss).
    func commandsChanged() {
        if holdingChanges { return } // inside commands.dial: applied once the plan knows the dial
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
                ? planner.update(calls: commands.calls, dialPhase: { [commands] in commands.operations[$0]?.phase },
                                 nowMs: nowMs(), callsKnown: commands.callsKnown)
                : planner.sessionLost(nowMs: nowMs())
            apply(steps)
            followMedia()
            followScreen()
            collectUssd()
            if connected { syncIfDue() }
        } while again
        armCallTick()
    }

    private func apply(_ steps: [CallKitStep]) {
        guard !steps.isEmpty else { return }
        let calls = commands.calls
        callKit.apply(steps, callerName: { [weak self] handle in
            guard let self else { return handle }
            let sim = calls.values.first { $0.number == handle }?.simRef ?? Data()
            return self.callerName(handle, simRef: sim)
        }, send: { [weak self] req in _ = self?.send(req) })
        for step in steps {
            switch step {
            case .dialBound(_, let ref):
                // The call dialled here became a call on the Android phone: the call screen shows it.
                screenCall = ref
                dialingNumber = nil
            case .dialFailed:
                onLog?("PHONE dial failed")
            case .postNotice(let kind, let ref, _):
                postCallNotice(kind, ref)
            case .removeNotice(let kind, let ref):
                notifier.removeCall(kind, ref: ref)
            default:
                break
            }
        }
    }

    /// Switch 1 off or a refused report: the ring as a notification (normal interruption level; Time Sensitive needs its
    /// entitlement, an owner action). The honest-limit notices only while the app is not in front: in front the call
    /// screen already says that the call's audio stays on the Android phone (ADR-0010 "The honest limit" (3)).
    private func postCallNotice(_ kind: CallNoticeKind, _ ref: Data) {
        if kind != .incoming, UIApplication.shared.applicationState == .active { return }
        notifier.postCall(kind, ref: ref, title: callTitle(ref))
    }

    /// A call's title: the contact's name or the formatted number, with the SIM's name when there are several.
    private func callTitle(_ ref: Data) -> String {
        guard let c = commands.calls[ref] else { return String(localized: "calls.unknown_number") }
        return [displayName(c.number, presentation: c.presentation), simName(c.simRef)].compactMap { $0 }
            .joined(separator: " · ")
    }

    /// CallKit's answer was fulfilled: ring only, its CallKit call ends by a report and the call goes on the app's screen.
    private func answered(_ uuid: UUID) {
        apply(planner.answerPerformed(uuid, nowMs: nowMs()))
        commandsChanged()
    }

    /// CallKit refused to report a ringing call (NF-1 (c)): it falls back to the notification, for that call only (not
    /// for the person's block list); `missingVoIPBackgroundMode` makes switch 1 "Not available".
    private func reportRefused(_ uuid: UUID, _ refusal: CallKitRefusal) {
        apply(planner.reportRefused(uuid, refusal))
        if refusal == .missingVoIPBackgroundMode { onLog?("PHONE system call screen not available; calls ring as notifications") }
        commandsChanged()
    }

    /// Amendment 1: the call audio's engine lines (`MediaCallAudio`, whose code stays as it is) tell whether a call's
    /// audio runs on this iPhone; a call kept for it falls back to ring only when it never starts or stops.
    private func mediaLine(_ line: String) {
        let running: Bool
        if line == "MEDIA engine started" {
            running = true
        } else if line.hasPrefix("MEDIA engine stopped") || line.hasPrefix("MEDIA engine not started") {
            running = false
        } else {
            return
        }
        let steps = planner.mediaChanged(running: running)
        apply(steps)
        if !steps.isEmpty { commandsChanged() }
    }

    /// A tap on a call notification: the app's call screen, with that call if it is still up.
    private func openCall(hex: String?) {
        if let hex, let ref = commands.calls.keys.first(where: { CallNoticeTap.hex($0) == hex }) { screenCall = ref }
        if screenCall != nil || dialingNumber != nil { showCallScreen = true }
    }

    /// The media follows CallKit: a MEDIA channel only while a call is up.
    private func followMedia() { media.setCallUp(planner.hasCalls) }

    /// While the plan needs the clock (a dial's watchdog, the media wait, the reconnect grace), it is checked every
    /// second; nothing is sent by this tick.
    private func armCallTick() {
        guard planner.needsClock else {
            callTick?.cancel()
            callTick = nil
            return
        }
        guard callTick == nil else { return }
        callTick = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                self.commandsChanged()
            }
        }
    }

    /// The call screen follows the calls: the dialled one once bound (`dialBound`), else the first live one; closed when
    /// none is left.
    private func followScreen() {
        if let ref = screenCall, commands.calls[ref] != nil { return }
        if dialingNumber != nil && planner.hasUnboundDial { return } // still dialling
        dialingNumber = nil
        screenCall = commands.calls.values.sorted { $0.callRef.lexicographicallyPrecedes($1.callRef) }.first?.callRef
        if screenCall == nil { showCallScreen = false }
    }

    /// Unpair, or a new pairing committed: everything this iPhone held about the Android phone's messages, contacts and
    /// calls goes, the stored SMS notice mark too, the command client's records (PRIVACY_DATA_MAP RC3) and this app's
    /// notifications in Notification Center (RC2).
    func clear() {
        notifier.removeAll()
        store.clear()
        window = SyncWindow() // the earlier phone's SMS dates must not arm the new pairing's requests (WS-I §8.13)
        RichTextCache.shared.clear()
        ussdLines.removeAll()
        ussdOps.removeAll()
        // Its operations (destinations, texts, dialled numbers, digits, USSD codes and answers), their stored copies and
        // debug bodies, recent messages and missed calls. Its change reaches `commandsChanged` at once.
        commands.forgetPairing()
        version += 1
    }

    private func nowMs() -> UInt64 { DispatchTime.now().uptimeNanoseconds / 1_000_000 }

    // MARK: Screens

    func screenOpened() { notifier.requestAuthorization() }

    var sims: [SCv1_SimStatus] { commands.deviceStatus?.sims ?? [] }

    func serves(_ f: SCv1_CatalogueFeature) -> Bool { commands.deviceStatus?.features.contains(f) == true }

    /// The SIM for the call placed by the next `CXStartCallAction` (chosen on the keypad).
    @ObservationIgnored private var nextCallSim: Data?

    /// Dial from the app (keypad, recents, contacts, a number in a message, a call from the Phone app): a service code
    /// goes to the USSD sheet (Tether, owner 2026-12-01); a number opens the call screen and is dialled through CallKit's
    /// start action only with a media route (`placeCall`, ADR-0010 Amendment 1), else straight with `call_dial`.
    func dial(_ typed: String, sim: Data? = nil) {
        switch NumberShape.of(typed) {
        case .dialable(let n):
            guard commands.connected else { lastIssue = .notConnected; return }
            guard serves(.callDial) else { lastIssue = .featureNotServed; return }
            guard let simRef = sim ?? SimChoice.preferred(sims, for: .calls)?.simRef else { lastIssue = .simUnavailable; return }
            lastIssue = nil
            dialingNumber = n
            screenCall = nil
            showCallScreen = true
            if planner.dialsThroughCallKit {
                nextCallSim = simRef
                callKit.startOutgoing(number: n)
            } else {
                _ = placeDial(UUID(), n, simRef: simRef, callKit: false)
            }
        case .serviceCode(let code):
            showUssd = true
            sendUssd(code, sim: sim)
        case .invalidServiceCode: lastIssue = .serviceCodeRefused
        case .empty, .invalid: lastIssue = .invalidNumber
        }
    }

    /// CallKit's start action (a dial from the app with a media route).
    private func placeCall(_ uuid: UUID, _ number: String) -> Bool {
        guard let simRef = nextCallSim ?? SimChoice.preferred(sims, for: .calls)?.simRef else {
            lastIssue = .simUnavailable
            dialingNumber = nil
            return false
        }
        nextCallSim = nil
        return placeDial(uuid, number, simRef: simRef, callKit: true)
    }

    /// CallKit refused the start transaction: the same number is dialled without CallKit.
    private func dialWithoutCallKit(_ number: String) {
        guard let simRef = nextCallSim ?? SimChoice.preferred(sims, for: .calls)?.simRef else {
            lastIssue = .simUnavailable
            dialingNumber = nil
            if screenCall == nil { showCallScreen = false }
            return
        }
        nextCallSim = nil
        _ = placeDial(UUID(), number, simRef: simRef, callKit: false)
    }

    /// `call_dial` for [uuid]: the plan learns the dial before it sees the client's change.
    private func placeDial(_ uuid: UUID, _ number: String, simRef: Data, callKit viaCallKit: Bool) -> Bool {
        holdingChanges = true
        let result = commands.dial(simRef: simRef, number: number)
        holdingChanges = false
        defer { commandsChanged() }
        switch result {
        case .success(let op):
            planner.outgoingStarted(uuid, operation: op, nowMs: nowMs(), callKit: viaCallKit)
            onLog?("PHONE dial started callkit=\(viaCallKit)")
            return true
        case .failure(let issue):
            lastIssue = issue
            dialingNumber = nil
            if screenCall == nil { showCallScreen = false }
            return false
        }
    }

    // MARK: Calls from the Phone app (INStartCallIntent, D22 switch 2)

    /// A number from the Phone app's Recents or a contact card: the app asks which Android SIM to use before dialling.
    func callFromPhoneApp(_ number: String) {
        phoneAppCall = number
        onLog?("PHONE call from the Phone app: confirmation shown")
    }

    func confirmPhoneAppCall(sim: Data) {
        guard let n = phoneAppCall else { return }
        phoneAppCall = nil
        dial(n, sim: sim)
    }

    func cancelPhoneAppCall() { phoneAppCall = nil }

    /// An action on the call screen: through CallKit while CallKit holds the call, else straight to the gateway. A tap
    /// CallKit refuses goes to the gateway directly (NF-1 (b), `screenActionRefused`): one command per tap, and a refusal
    /// is shown, never swallowed.
    func act(_ action: CallUserAction, callRef: Data) {
        switch planner.screenAction(action, callRef: callRef) {
        case .callKit(let uuid): callKit.requestAction(action, uuid: uuid)
        case .direct: sendDirect(action, callRef)
        }
    }

    /// The tap's one gateway command; the client's refusal is shown.
    private func sendDirect(_ action: CallUserAction, _ callRef: Data) {
        guard let req = CallKitPlanner.directRequest(action, callRef: callRef, status: commands.calls[callRef]?.status)
        else { lastIssue = .invalidDigit; return }
        if case .failure(let i) = send(req) { lastIssue = i } else { lastIssue = nil }
    }

    /// CallKit refused a tap's transaction: its command goes directly, unless CallKit performed it already.
    private func screenActionRefused(_ action: CallUserAction, _ uuid: UUID) {
        guard let ref = planner.screenActionRefused(action, uuid: uuid) else { return }
        onLog?("PHONE call action sent directly after a CallKit refusal")
        sendDirect(action, ref)
        commandsChanged()
    }

    /// Ends the call being dialled before the Android phone reported it (the end is sent once it appears).
    func cancelDialling() {
        if let uuid = planner.unboundDial {
            if planner.isCallKit(uuid) {
                callKit.requestAction(.end, uuid: uuid)
            } else {
                _ = planner.userAction(.end, uuid: uuid) // no CallKit: the end follows as a step once bound
            }
        }
        dialingNumber = nil
        if screenCall == nil { showCallScreen = false }
    }

    private func perform(_ action: CallUserAction, _ uuid: UUID) -> Bool {
        let screenTap = planner.isScreenTap(action, uuid: uuid)
        switch planner.userAction(action, uuid: uuid) {
        case .send(let requests):
            for r in requests {
                if case .failure(let issue) = send(r) {
                    lastIssue = issue
                    planner.actionFailed(action, uuid: uuid)
                    return false
                }
            }
            if action == .answer, let ref = planner.callRef(for: uuid) { screenCall = ref; showCallScreen = true }
            return true
        case .fulfill, .fulfillAndDefer:
            return true
        case .fail:
            // A tap on the app's call screen that cannot be done is shown there (NF-1 (b)).
            if screenTap { lastIssue = commands.connected ? .actionNotOffered : .notConnected }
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

    // MARK: Messages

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

    // MARK: USSD

    /// One code per tap (`sendUssdRequest` on the Android phone); never resent. Its answer joins `ussdLines`.
    func sendUssd(_ typed: String, sim: Data?) {
        guard case .serviceCode(let code) = NumberShape.of(typed) else { lastIssue = .invalidTarget; return }
        guard let simRef = sim ?? SimChoice.preferred(sims, for: .calls)?.simRef else {
            addUssdLine(UssdLine(fromMe: false, text: CommandIssue.simUnavailable.text(language), failed: true))
            return
        }
        addUssdLine(UssdLine(fromMe: true, text: code))
        switch commands.ussd(simRef: simRef, code: code) {
        case .success(let op):
            ussdOps.append(op)
            lastIssue = nil
        case .failure(let issue):
            addUssdLine(UssdLine(fromMe: false, text: issue.text(language), failed: true))
        }
    }

    /// One line more; the oldest go beyond `maxUssdLines`.
    private func addUssdLine(_ line: UssdLine) {
        ussdLines.append(line)
        if ussdLines.count > Self.maxUssdLines { ussdLines.removeFirst(ussdLines.count - Self.maxUssdLines) }
    }

    /// A USSD operation still waiting for its answer.
    var ussdPending: Bool {
        ussdOps.contains { id in
            guard let op = commands.operations[id] else { return false }
            return op.ussdText == nil && op.ussdEnded == nil && !op.phase.isFinal && op.phase.issue == nil
        }
    }

    /// Shows each USSD operation's answer once; an operation whose line is shown, or that the client no longer holds
    /// (dropped, or Unpair), is no longer followed, so `ussdOps` holds only the ones still waiting.
    private func collectUssd() {
        var waiting: [Data] = []
        for id in ussdOps {
            guard let op = commands.operations[id] else { continue }
            if let text = op.ussdText {
                addUssdLine(UssdLine(fromMe: false, text: text))
            } else if let issue = op.phase.issue {
                addUssdLine(UssdLine(fromMe: false, text: issue.text(language), failed: true))
            } else if op.ussdEnded != nil {
                addUssdLine(UssdLine(fromMe: false, text: String(localized: "calls.ussd.no_answer"), failed: true))
            } else {
                waiting.append(id)
            }
        }
        ussdOps = waiting
    }

    // MARK: Sync

    /// The person asked for older history. SMS: one page older than the oldest one held, by explicit fetch
    /// (`ConversationStore.loadOlder`: never notified, the cursor and the notice mark untouched); at the cursor sync's
    /// session cap (more than 1 000 SMS inside the window; after a relaunch it starts again at the window's oldest row)
    /// the tap also lifts the cap, so the newer rows the sync has not reached come too (WS-I §8.13); `MessagesView`
    /// offers the tap there whatever is older (`OlderMessages.offersTap`, §8.14), and a tap with nothing older to ask
    /// only lifts the cap. Call log: as before, the whole history from its cursor, past the session's page cap.
    func loadMore(_ d: SCv1_SyncDataset) {
        if d == .sms {
            store.loadOlder(client: commands)
            if pacer.reachedCap(.sms) {
                pacer.allowMore(.sms)
                syncIfDue()
            }
            version += 1
            return
        }
        window.askEverything(d)
        pacer.allowMore(d)
        syncIfDue()
    }

    func reachedHistoryCap(_ d: SCv1_SyncDataset) -> Bool { pacer.reachedCap(d) }

    /// Pull to refresh: a fresh status, and the datasets asked again from the stored cursors.
    func refresh() {
        commands.requestStatus()
        pacer.reset()
        syncIfDue(force: true)
    }

    private func syncIfDue(force: Bool = false) {
        // First the SMS rows above the notice mark, once per session, so they come before any cursor page of this round
        // (MESSAGES.md §5.3; the store holds a cursor sync's recovery while this fetch is under way). A fetch that can
        // ask nothing more in this session ends here and returns what it found.
        let ended = store.fetchGapIfDue(client: commands)
        for n in ended { notifier.post(n, title: title(for: n)) }
        if !ended.isEmpty { onLog?("PHONE sms sync notices=\(ended.count)") }
        store.fetchOlderIfDue(client: commands) // "Load older": a range that came back empty, a wider one below it
        let features = Set(commands.deviceStatus?.features ?? [])
        let needs = (force ? commands.needsSync.union([.sms, .callLog, .contacts]) : commands.needsSync).union(window.due)
        let due = pacer.due(needs: needs, wanted: [.sms, .callLog, .contacts], nowMs: nowMs()) { d in
            features.contains(d == .sms ? .smsSync : d == .callLog ? .callLogSync : .contactsSync)
        }
        let wall = UInt64(Date().timeIntervalSince1970 * 1000)
        for d in due {
            // Only the recent history until the sync has brought a row (SMS) or without a stored cursor (call log).
            if !window.request(d, client: commands, wallMs: wall) { pacer.notSent(d) }
        }
    }
}

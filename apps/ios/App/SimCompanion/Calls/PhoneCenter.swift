import CryptoKit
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

/// NF-2: the conversation a tapped SMS or "Not sent" notice opens (`ThreadTargetPresenter`), with a "Not sent" notice's
/// draft for the composer. Memory only.
struct ThreadTarget: Identifiable {
    let id = UUID()
    let route: SmsNoticeRoute
    let draft: String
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
    /// The D22 call switches (UserDefaults; PRIVACY_DATA_MAP C3), read again until they can be read (`followSwitches`).
    @ObservationIgnored private let integrations: IntegrationSettings
    @ObservationIgnored private var switches = SwitchFollower()
    /// The session's call snapshot is in (`CommandClient.callsKnown`): stale call notices are removed when it arrives.
    @ObservationIgnored private var wasCallsKnown = false
    @ObservationIgnored private var planner: CallKitPlanner
    @ObservationIgnored private var pacer = SyncPacer()
    @ObservationIgnored private let callKit: CallController
    /// The call's audio over the MEDIA channel (WS-G); held here, CallKit's `audio` hook is weak.
    @ObservationIgnored let media = MediaCallAudio()
    @ObservationIgnored private let notifier = LocalNotifier()
    /// Switch 3 (D22): the Android phone's contacts as a list in the Contacts app (off unless turned on; iOS 18+, and only
    /// in a build from `project-contacts.yml`). Its own state is observed by the view.
    @ObservationIgnored let contactsProvider: ContactsProviderSwitch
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

    /// NF-2: a tapped SMS or "Not sent" notice, until its sheet is closed (`ThreadTargetPresenter`).
    var threadTarget: ThreadTarget?
    /// Its text's row was asked for (the conversation was not held: iOS ended the app since).
    @ObservationIgnored private var threadTargetFetched = false
    /// NF-2: the key of the conversation tokens (`NoticeKeyFile`; PRIVACY_DATA_MAP C25), read once, deleted at Unpair.
    @ObservationIgnored private let noticeKeyFile = NoticeKeyFile.applicationSupport()
    @ObservationIgnored private var noticeKey: Data?
    @ObservationIgnored private var replyDedupe = ReplyDedupe()
    /// Replies waiting for a change of the client or the store, or for their plan's bound (`waitForChange`).
    @ObservationIgnored private var replyWaiters: [CheckedContinuation<Void, Never>] = []
    /// Counts Unpair and new pairings: a reply that began before one ends without a notice.
    @ObservationIgnored private var pairingGeneration = 0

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
        followSwitches()
        version += 1
    }

    /// Reads the switches again and applies a change (review of D22, finding 1): at launch, at every change of the
    /// command client, when protected data becomes available (a Bluetooth relaunch before the first unlock reads
    /// nothing from UserDefaults) and when the person changes one. The pre-RC1 value is removed only once protected data
    /// is available, never by a write before the first unlock.
    private func followSwitches() {
        guard let s = switches.refresh(integrations, protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable,
                                       mediaRoute: Self.labMediaRoute) else { return }
        planner.policy = s.policy
        callKit.applyRecentsSetting(s.recents)
        onLog?("PHONE switches system_call_screen=\(s.policy.systemCallScreen) recents=\(s.recents)")
    }

    /// The cursor sync's 90-day window (`SyncWindow`, WS-I §8.11): SMS keep it until a page brings a row; the call log
    /// as before (only without a stored cursor; "Load older calls" asks for everything).
    @ObservationIgnored private var window = SyncWindow()

    init(commands: CommandClient) {
        self.commands = commands
        // The switches start at the privacy default (off) and are read by `followSwitches` below and again later: the
        // value of builds before D22 goes there, once protected data is available, and never counts as consent (C3).
        integrations = IntegrationSettings(store: UserDefaults.standard)
        planner = CallKitPlanner(policy: .off)
        callKit = CallController(recents: false)
        // Switch 3 is kept in the same settings (C23); the switch decides only once protected data is available.
        contactsProvider = ContactsProviderSwitch(client: commands, settings: integrations)
        callKit.onAction = { [weak self] action, uuid in self?.perform(action, uuid) ?? false }
        callKit.onAnswered = { [weak self] uuid in self?.answered(uuid) }
        callKit.onReportRefused = { [weak self] uuid, refusal in self?.reportRefused(uuid, refusal) }
        callKit.onActionRefused = { [weak self] action, uuid in self?.screenTapRefused(action, uuid) }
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
        contactsProvider.onLog = { [weak self] l in self?.onLog?(l) }
        // A tap on a call notification opens the app's call screen.
        NotificationCenter.default.addObserver(forName: CallNoticeTap.name, object: nil, queue: .main) { [weak self] n in
            let ref = n.userInfo?[CallNoticeTap.callRefKey] as? String
            MainActor.assumeIsolated { self?.openCall(hex: ref) }
        }
        // NF-2: a tap on an SMS or "Not sent" notice opens its conversation (with the draft).
        NotificationCenter.default.addObserver(forName: SmsNoticeTap.name, object: nil, queue: .main) { [weak self] n in
            let route = n.userInfo?[SmsNoticeTap.routeKey] as? SmsNoticeRoute
            let draft = n.userInfo?[SmsNoticeTap.draftKey] as? String ?? ""
            MainActor.assumeIsolated { if let route { self?.openThread(route, draft: draft) } }
        }
        // Review of D22: the switches can be read once protected data is available (findings 1), and a session lost
        // while the app goes to the background ends its ring and notices at once (finding 2: iOS suspends the app,
        // the call tick stops).
        for name in [UIApplication.protectedDataDidBecomeAvailableNotification, UIApplication.didEnterBackgroundNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.commandsChanged() }
            }
        }
        followSwitches()
        removeStaleCallNotices() // notices of an earlier process (finding 8)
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
        case .contactsPage? where commands.fetchDataset(answering: e.correlationID) == nil: pacer.answered(.contacts)
        // A cursor refused (CURSOR_INVALID; also the earlier pairing's cursor at a new one): the client starts that dataset
        // again from an empty cursor. Asked again at once, not after the pacer's time-out, which nothing may come to
        // check on a quiet link (WS-I §8.13). Other errors keep the time-out: the same request would only be refused again.
        case .error(let r)? where r.code == .cursorInvalid:
            if let d = commands.syncDataset(answering: e.correlationID) { pacer.answered(d) }
        default: break
        }
        // The store asks the client which of its sync requests a page or an error answers: before the client forgets it.
        contactsProvider.observe(e) // switch 3's re-read (explicit fetches) and dataset_changed(CONTACTS)
        let notices = store.observe(e, client: commands)
        for n in notices { notify(n) }
        if case .smsPage? = e.body, !notices.isEmpty { onLog?("PHONE sms sync notices=\(notices.count)") }
        switch e.body {
        case .smsPage?, .smsEvent?, .callLogPage?, .contactsPage?, .missedCall?: version += 1
        default: break
        }
    }

    /// A notice to Notification Center; for a received SMS (NF-2) with its route and, when its sender can get a reply,
    /// the Reply action.
    private func notify(_ n: PhoneNotice) {
        var canReply = false
        if case .message(_, let address, _) = n { canReply = NumberShape.canReply(to: address) }
        notifier.post(n, title: title(for: n), route: route(for: n), canReply: canReply)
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
        wakeReplies() // NF-2: a reply waiting for the session, the text's row or its answer looks again
        if holdingChanges { return } // inside commands.dial: applied once the plan knows the dial
        if applying { again = true; return } // a command sent below changes the client again: handled in this loop
        applying = true
        defer { applying = false }
        repeat {
            again = false
            version += 1
            followSwitches()
            let connected = commands.connected
            if connected != wasConnected {
                wasConnected = connected
                pacer.reset()
                onLog?("PHONE session connected=\(connected)")
                contactsProvider.sessionChanged(connected: connected)
            }
            // A session lost in the background ends at once: iOS suspends the app, no tick runs through the grace.
            let steps = connected
                ? planner.update(calls: commands.calls, dialPhase: { [commands] in commands.operations[$0]?.phase },
                                 nowMs: nowMs(), callsKnown: commands.callsKnown)
                : planner.sessionLost(nowMs: nowMs(), canWait: UIApplication.shared.applicationState != .background)
            apply(steps)
            if commands.callsKnown && !wasCallsKnown { removeStaleCallNotices() } // the session's snapshot is in
            wasCallsKnown = commands.callsKnown
            followMedia()
            followScreen()
            collectUssd()
            if connected { syncIfDue(); contactsProvider.startIfDue(); askThreadTargetRow() }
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
        if !kind.postsWhileAppInFront, UIApplication.shared.applicationState == .active { return }
        notifier.postCall(kind, ref: ref, title: callTitle(ref))
    }

    /// Call notices this plan does not hold go from Notification Center: those of an earlier process (a notice
    /// outlives it) and of calls that are over (review of D22, finding 8). Read when the list arrives.
    private func removeStaleCallNotices() {
        notifier.removeStaleCalls { [weak self] in self?.planner.postedNoticeIdentifiers ?? [] }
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
        contactsProvider.forgetPairing() // disable() and the file in the App Group container (PRIVACY_DATA_MAP C23)
        // NF-2: a reply under way ends without a notice (the next wake sees the new generation); a tapped notice's target,
        // the responses claimed and the tokens' key go with the pairing (its notices went above).
        pairingGeneration += 1
        wakeReplies()
        replyDedupe.forgetAll()
        threadTarget = nil
        noticeKey = nil
        noticeKeyFile.clear()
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

    /// [number] comes with the confirmation dialog: SwiftUI clears its `isPresented` binding, and so `phoneAppCall`,
    /// before a button's action runs (review of D22, finding 3).
    func confirmPhoneAppCall(_ number: String, sim: Data) {
        phoneAppCall = nil
        dial(number, sim: sim)
    }

    func cancelPhoneAppCall() { phoneAppCall = nil }

    /// An action on the call screen: through CallKit while CallKit holds the call, else straight to the gateway. A tap
    /// CallKit refuses goes to the gateway directly (NF-1 (b), `screenTapRefused`): one command per tap, computed from
    /// the call's status at the tap, and a refusal is shown, never swallowed. The plan decides (`CallKitPlanner`,
    /// host-tested); this only executes.
    func act(_ action: CallUserAction, callRef: Data) {
        let status = commands.calls[callRef]?.status
        let out = withHeldChanges {
            planner.screenTap(action, callRef: callRef, status: status, send: { self.issue(sending: $0) })
        }
        tapped(out, action)
    }

    /// CallKit refused a tap's transaction: its command goes directly, unless CallKit performed it already.
    private func screenTapRefused(_ action: CallUserAction, _ uuid: UUID) {
        let out = withHeldChanges { planner.screenTapRefused(action, uuid: uuid, send: { self.issue(sending: $0) }) }
        if out != .nothing { onLog?("PHONE call action sent directly after a CallKit refusal") }
        tapped(out, action)
    }

    private func tapped(_ out: TapOutcome, _ action: CallUserAction) {
        switch out {
        case .throughCallKit(let uuid): callKit.requestAction(action, uuid: uuid)
        case .done(let issue): lastIssue = issue
        case .nothing: break
        case .steps(let steps):
            apply(steps)
            commandsChanged()
        }
    }

    /// Ends the call being dialled before the Android phone reported it: through CallKit for a CallKit dial (a tap
    /// like the others), else the end is sent once it appears.
    func cancelDialling() {
        tapped(planner.cancelDial(), .end)
        dialingNumber = nil
        if screenCall == nil { showCallScreen = false }
    }

    /// CallKit's action (its own screen, a headset, or a tap sent through it): the plan decides and sends; the steps
    /// that follow (a failed answer's notice) are applied once CallKit has the action's result.
    private func perform(_ action: CallUserAction, _ uuid: UUID) -> Bool {
        let connected = commands.connected
        let out = withHeldChanges {
            planner.perform(action, uuid: uuid, connected: connected, send: { self.issue(sending: $0) })
        }
        if let issue = out.issue { lastIssue = issue }
        if let ref = out.showCall {
            screenCall = ref
            showCallScreen = true
        }
        if !out.steps.isEmpty {
            let steps = out.steps
            Task { @MainActor [weak self] in
                self?.apply(steps)
                self?.commandsChanged()
            }
        }
        return out.fulfill
    }

    /// Runs [body], which may hand commands to the client while the plan is being changed: the client reports each
    /// change at once, so its changes are applied after [body] (as `placeDial` does).
    private func withHeldChanges<T>(_ body: () -> T) -> T {
        let held = holdingChanges
        holdingChanges = true
        let result = body()
        holdingChanges = held
        if !held { commandsChanged() }
        return result
    }

    /// One command to the client: nil when it was handed to the link, else why not.
    private func issue(sending r: CallCommandRequest) -> CommandIssue? {
        if case .failure(let issue) = send(r) { return issue }
        return nil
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
        switch submitMessage(to: address, body: typed, sim: sim ?? SimChoice.preferred(sims, for: .sms)?.simRef) {
        case .success:
            lastIssue = nil
            return true
        case .failure(let issue):
            lastIssue = issue
            return false
        }
    }

    /// The one `sms_send` path, of the composer (`sendMessage`) and of NF-2's Reply: the text as the send button sends
    /// it, a number (never a service code), on [sim] (nil: none to use); listed in the thread until the gateway lists it.
    private func submitMessage(to address: String, body typed: String, sim: Data?) -> Result<Data, CommandIssue> {
        guard let body = MessageText.sendable(typed) else { return .failure(.invalidTarget) }
        let n: String
        switch NumberShape.of(address) {
        case .dialable(let d): n = d
        case .serviceCode, .invalidServiceCode: return .failure(.serviceCodeRefused)
        case .empty, .invalid: return .failure(.invalidNumber)
        }
        guard let simRef = sim else { return .failure(.simUnavailable) }
        let result = commands.sendSms(simRef: simRef, to: n, body: body)
        if case .success(let op) = result {
            let now = UInt64(Date().timeIntervalSince1970 * 1000)
            store.addOutgoing(OutgoingMessage(operationID: op, address: n, body: body, createdMs: now))
            version += 1
        }
        return result
    }

    // MARK: NF-2: notices of received SMS, their Reply and their tap

    /// The conversation tokens under the stored key, made at the first SMS notice when [create]; nil without a key (the
    /// notice then uses the shared thread and offers no Reply).
    private func tokens(create: Bool) -> ConversationTokens? {
        if noticeKey == nil {
            noticeKey = create
                ? noticeKeyFile.loadOrCreate { n in Data((0..<n).map { _ in UInt8.random(in: 0...255) }) }
                : noticeKeyFile.load()
        }
        guard let key = noticeKey else { return nil }
        let symmetric = SymmetricKey(data: key)
        return ConversationTokens(mac: { Data(HMAC<SHA256>.authenticationCode(for: $0, using: symmetric)) })
    }

    /// A received SMS's route (its conversation's token, its gateway id, the SIM it came in on); nil for other notices.
    private func route(for n: PhoneNotice) -> SmsNoticeRoute? {
        guard case .message(let id, let address, _) = n else { return nil }
        let token = address.isEmpty ? nil : tokens(create: true)?.token(address: address)
        let sim = store.messages[id]?.simRef ?? Data()
        return SmsNoticeRoute(kind: .message, conversation: token, messageID: id, simRef: sim)
            ?? SmsNoticeRoute(kind: .message, conversation: token, messageID: id, simRef: Data())
    }

    /// Where a reply to [route] goes, from what this iPhone holds now (`ConversationTokens.destination`).
    private func destination(_ route: SmsNoticeRoute) -> String? {
        tokens(create: false)?.destination(for: route, message: store.messages[route.messageID],
                                           conversations: store.conversations)
    }

    /// A Reply from an SMS notice (`NoticeActions.reply`, under a background task). The plan (`ReplyPlan`) waits a bounded
    /// time for the session, the Android phone's status and the conversation, then at most one `sms_send` goes out on
    /// the SIM the text came in on, through the composer's path; a reply not sent or not confirmed gets a notice with the
    /// draft. A repeated delivery of the same response sends nothing. Log: the action and the outcome class only.
    func reply(_ route: SmsNoticeRoute, requestID: String, actionID: String, text: String) async {
        guard replyDedupe.claim(requestID: requestID, actionID: actionID, text: text) else {
            return endReply(.duplicate, route, text)
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return endReply(.emptyText, route, text) }
        let generation = pairingGeneration
        var plan = ReplyPlan(startedMs: nowMs(), noticeSim: route.simRef)
        while true {
            let facts = ReplyPlan.Facts(connected: commands.connected, statusKnown: commands.deviceStatus != nil,
                                        destination: plan.operationID == nil ? destination(route) : nil,
                                        sims: sims.map(\.simRef),
                                        phase: plan.operationID.flatMap { commands.operations[$0]?.phase })
            let step = generation == pairingGeneration ? plan.next(nowMs: nowMs(), facts: facts) : plan.forget()
            switch step {
            case .wait(let until):
                await waitForChange(untilMs: until)
            case .fetchMessage:
                commands.requestFetch(.sms, ranges: [route.messageID...route.messageID], pageSize: 1)
            case .send(let to, let sim):
                if case .finish(let o) = plan.sent(submitMessage(to: to, body: text, sim: sim), nowMs: nowMs()) {
                    return endReply(o, route, text)
                }
            case .finish(let o):
                return endReply(o, route, text)
            }
        }
    }

    private func endReply(_ outcome: ReplyOutcome, _ route: SmsNoticeRoute, _ text: String) {
        onLog?("NOTIFY action=reply outcome=\(outcome.rawValue)")
        guard outcome.notice != .none else { return }
        notifier.postReply(outcome.notice, route: route, name: destination(route).map { displayName($0) }, draft: text)
    }

    /// Until the client or the store changes (`commandsChanged`) or [untilMs] (monotonic) passes: one timer per wait,
    /// cancelled when the wait ends, so nothing runs past the plan's bound.
    private func waitForChange(untilMs: UInt64) async {
        let now = nowMs()
        let delay = untilMs > now ? untilMs - now : 0
        let timer = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: delay * 1_000_000) } catch { return }
            self?.wakeReplies()
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in replyWaiters.append(c) }
        timer.cancel()
    }

    private func wakeReplies() {
        let waiting = replyWaiters
        replyWaiters.removeAll()
        for c in waiting { c.resume() }
    }

    /// A tap on an SMS or "Not sent" notice: its conversation over the session screen, with the draft in the composer.
    private func openThread(_ route: SmsNoticeRoute, draft: String) {
        let target = ThreadTarget(route: route, draft: draft)
        threadTarget = target
        threadTargetFetched = false
        onLog?("NOTIFY action=open outcome=\(conversation(for: target) == nil ? "waiting" : "found")")
        askThreadTargetRow()
    }

    /// The conversation of [target], once this iPhone holds it (after a relaunch: when the sync or the fetch brings it).
    func conversation(for target: ThreadTarget) -> Conversation? {
        tokens(create: false)?.conversation(target.route.conversation, in: store.conversations)
    }

    /// A tapped notice whose conversation is not held (iOS ended the app since): its text's row is asked once.
    private func askThreadTargetRow() {
        guard let t = threadTarget, !threadTargetFetched, commands.connected, conversation(for: t) == nil else { return }
        threadTargetFetched = commands.requestFetch(.sms, ranges: [t.route.messageID...t.route.messageID], pageSize: 1) != nil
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
        contactsProvider.refresh()
    }

    private func syncIfDue(force: Bool = false) {
        // First the SMS rows above the notice mark, once per session, so they come before any cursor page of this round
        // (MESSAGES.md §5.3; the store holds a cursor sync's recovery while this fetch is under way). A fetch that can
        // ask nothing more in this session ends here and returns what it found.
        let ended = store.fetchGapIfDue(client: commands)
        for n in ended { notify(n) }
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

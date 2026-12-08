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

/// NF-2: the conversation a tapped SMS, "Not sent" or "Not confirmed" notice opens (`ThreadTargetPresenter`), with a
/// "Not sent" / "Not confirmed" notice's draft for the composer, and that notice's title and subtitle, so that a draft
/// whose sheet never came up can be posted again as the same notice (`PhoneCenter.sceneEnteredBackground`). Memory only.
struct ThreadTarget: Identifiable, Sendable {
    let id = UUID()
    let route: SmsNoticeRoute
    /// The one identifier its draft notice has (`sms-reply-…`): the tapped reply notice's own, else a new one.
    let noticeID: String
    let draft: String
    let title: String
    let subtitle: String
}

/// NF-2: counts the expiry's notices handed to Notification Center; [done] runs once all are there.
@MainActor
private final class NoticeCountdown {
    private var left: Int
    private let done: @MainActor () -> Void

    init(_ count: Int, done: @escaping @MainActor () -> Void) {
        left = count
        self.done = done
    }

    func tick() {
        left -= 1
        if left == 0 { done() }
    }
}

/// NF-2: one reply under way (`PhoneCenter.reply`): its plan, what it sends, and the answer to its one-row fetch.
@MainActor
private final class ReplyRun {
    var plan: ReplyPlan
    let route: SmsNoticeRoute
    let text: String
    /// The correlation id of the one-row fetch for the text replied to, once asked.
    var fetch: Data?
    /// The gateway answered that fetch: with the row (`fetchedRow`), or without it (its word that the row is gone).
    var fetchAnswered = false
    var fetchedRow: SCv1_SmsMessage?
    /// Ended by `PhoneCenter.expireReplies`, which logged it and handed its notice to Notification Center.
    var endedByExpiry = false

    init(plan: ReplyPlan, route: SmsNoticeRoute, text: String) {
        self.plan = plan
        self.route = route
        self.text = text
    }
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
    /// whose event was lost (MESSAGES.md §5.3, companion behaviour), and NF-3's read marks (gateway ids only,
    /// PRIVACY_DATA_MAP C26) so that what was read here stays read; everything else in the store is memory only.
    @ObservationIgnored let store = ConversationStore(noticeMarks: SmsNoticeMarkFile.applicationSupport(),
                                                      readMarks: ReadMarksFile.applicationSupport())
    /// The D22 call switches (UserDefaults; PRIVACY_DATA_MAP C3), read again until they can be read (`followSwitches`).
    @ObservationIgnored private let integrations: IntegrationSettings
    /// NF-2 (D27): the "Reply from the Lock Screen without unlocking" value the SMS category was last set with.
    @ObservationIgnored private var appliedLockScreenReply: Bool?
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
    /// Names from this iPhone's own Contacts for numbers the Android phone has no name for (spec §18; off unless turned
    /// on on the shell's General page). Its own state is observed by the view.
    @ObservationIgnored let contactNames: ContactNamesSwitch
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

    /// NF-2: tapped SMS, "Not sent" and "Not confirmed" notices, oldest first, each with its draft, from the tap until
    /// its sheet has been shown and closed. A later tap never replaces one (review round 3, N4): it waits behind it.
    private(set) var pendingThreads = PendingThreads<ThreadTarget>()
    /// The head's sheet is asked for (`ThreadTargetPresenter`): once no other sheet of these screens is open.
    private(set) var threadTargetPresented = false
    /// The target whose sheet is asked for or shown.
    var threadTarget: ThreadTarget? { threadTargetPresented ? pendingThreads.head : nil }
    /// The target whose sheet appeared (only then may closing the sheet drop it and its draft).
    @ObservationIgnored private var threadTargetShown: UUID?
    /// Bumped by a tap on a notice: every open sheet of these screens that holds none of the person's input closes
    /// (`View.heldInput`); one that holds input stays, and the thread waits until it has closed (review round 3, N3).
    private(set) var presentationsCleared = 0
    /// The open sheets of these screens (`View.heldInput`) and whether each holds the person's input.
    @ObservationIgnored private var presentations: [UUID: Bool] = [:]
    /// How long closing presentations get before the thread's sheet is asked for (their animation), and before a request
    /// that did not show the sheet is checked; how many requests one wait makes at most.
    static let threadTargetDelayMs = 600
    static let threadTargetAttempts = 3
    /// The latest scheduled request or check (an earlier one that fires later does nothing).
    @ObservationIgnored private var threadRequest = 0
    /// Targets whose text's row was asked for (the text was not held: iOS ended the app since).
    @ObservationIgnored private var threadRowsAsked: Set<UUID> = []
    /// The shown sheet's text (its composer, or its draft shown as text), posted as its draft notice at the background.
    @ObservationIgnored private var shownText = ""
    /// The shown sheet's content disappeared while its sheet was still asked for: its close comes next (a swipe), or a
    /// child sheet covers it. Settled by whichever comes next: the close, or its appearing again.
    @ObservationIgnored private var threadSheetGone: UUID?
    /// NF-2: the key of the conversation tokens (`NoticeKeyFile`; PRIVACY_DATA_MAP C25), read once, deleted at Unpair.
    @ObservationIgnored private let noticeKeyFile = NoticeKeyFile.applicationSupport()
    @ObservationIgnored private var noticeKey: Data?
    @ObservationIgnored private var replyDedupe = ReplyDedupe()
    /// Replies waiting for a change of the client or the store, or for their plan's bound (`waitForChange`).
    @ObservationIgnored private var replyWaiters: [CheckedContinuation<Void, Never>] = []
    /// Replies under way (`expireReplies` ends them all).
    @ObservationIgnored private var replyRuns: [ReplyRun] = []
    /// The replies' clock counts the time the device sleeps (`ContinuousClock`), unlike `nowMs()`: a wait cut short by
    /// iOS stopping the app finds its bound passed when the app runs again, and never sends then.
    @ObservationIgnored private let replyClockOrigin = ContinuousClock.now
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

    /// NF-2, owner decision D27 (NATIVE-FEEL §9 Q1): "Reply from the Lock Screen without unlocking", off unless the
    /// person turns it on after the warning (`PhoneView`). Kept like switches 1 and 2 (not reset at Unpair). A change sets
    /// the SMS category again, so the Reply action asks for an unlock again, or no longer does.
    var lockScreenReply: Bool {
        get { _ = version; return integrations.lockScreenReply }
        set {
            integrations.lockScreenReply = newValue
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
        followLockScreenReply()
        guard let s = switches.refresh(integrations, protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable,
                                       mediaRoute: Self.labMediaRoute) else { return }
        planner.policy = s.policy
        callKit.applyRecentsSetting(s.recents)
        onLog?("PHONE switches system_call_screen=\(s.policy.systemCallScreen) recents=\(s.recents)")
    }

    /// NF-2 (D27): the SMS category follows the setting, read at the same moments as the switches (a launch before the
    /// first unlock read it as off); only a change is applied.
    private func followLockScreenReply() {
        let now = integrations.lockScreenReply
        guard now != appliedLockScreenReply else { return }
        appliedLockScreenReply = now
        NoticeSetup.registerCategories(lockScreenReply: now)
        onLog?("NOTIFY lock_screen_reply=\(now)")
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
        contactNames = ContactNamesSwitch(settings: integrations)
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
        notifier.onAuthorized = { [weak self] in self?.badgeAllowed() } // NF-3
        contactsProvider.onLog = { [weak self] l in self?.onLog?(l) }
        // The Android phone's names are matched under this iPhone's region too (the protocol carries no SIM country).
        store.numberRegion = region
        contactNames.onLog = { [weak self] l in self?.onLog?(l) }
        contactNames.onNames = { [weak self] index in
            guard let self else { return }
            self.store.setLocalNames(index)
            self.version += 1
        }
        NotificationCenter.default.addObserver(forName: NSLocale.currentLocaleDidChangeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.store.numberRegion = self.region
                self.version += 1
            }
        }
        // A tap on a call notification opens the app's call screen.
        NotificationCenter.default.addObserver(forName: CallNoticeTap.name, object: nil, queue: .main) { [weak self] n in
            let ref = n.userInfo?[CallNoticeTap.callRefKey] as? String
            MainActor.assumeIsolated { self?.openCall(hex: ref) }
        }
        // NF-2: a tap on an SMS, "Not sent" or "Not confirmed" notice opens its conversation (with the draft).
        NotificationCenter.default.addObserver(forName: SmsNoticeTap.name, object: nil, queue: .main) { [weak self] n in
            let route = n.userInfo?[SmsNoticeTap.routeKey] as? SmsNoticeRoute
            let draft = n.userInfo?[SmsNoticeTap.draftKey] as? String ?? ""
            let identifier = n.userInfo?[SmsNoticeTap.identifierKey] as? String ?? ""
            let title = n.userInfo?[SmsNoticeTap.titleKey] as? String ?? ""
            let subtitle = n.userInfo?[SmsNoticeTap.subtitleKey] as? String ?? ""
            MainActor.assumeIsolated {
                if let route {
                    self?.openThread(route, identifier: identifier, draft: draft, title: title, subtitle: subtitle)
                }
            }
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
        noteReplyFetch(e) // NF-2: before the client forgets which request a page answers
        window.observe(e, client: commands) // before the client: which cursor request a page answers
        // NF-3: the last page of the call log's cursor sync (before the client forgets which request it answers).
        var callLogSynced = false
        if case .callLogPage(let p)? = e.body, !p.hasMore_p {
            callLogSynced = commands.syncDataset(answering: e.correlationID) == .callLog
        }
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
        // NF-3: the gateway says so after the row is written: the missed calls noted before it are in the call log.
        case .datasetChanged(let d)? where authenticated && d.dataset == .callLog:
            store.readState.callLogChanged()
        default: break
        }
        // The store asks the client which of its sync requests a page or an error answers: before the client forgets it.
        contactsProvider.observe(e) // switch 3's re-read (explicit fetches) and dataset_changed(CONTACTS)
        let notices = store.observe(e, client: commands)
        if callLogSynced { store.readState.callLogSynced() } // NF-3: the list can show the calls it read
        switch e.body {
        case .smsPage?, .smsEvent?, .missedCall?, .callLogPage?: post(notices, followRead: true) // NF-3: read first
        default: post(notices, followRead: false)
        }
        if case .smsPage? = e.body, !notices.isEmpty { onLog?("PHONE sms sync notices=\(notices.count)") }
        switch e.body {
        case .smsPage?, .smsEvent?, .callLogPage?, .contactsPage?, .missedCall?: version += 1
        default: break
        }
    }

    /// The store's notices go to Notification Center. NF-3: the read state follows first ([followRead], or any notice),
    /// then only what still tells the person something is posted (`ConversationStore.needsPosting`): a text read as it
    /// came in (its thread on screen, the app in front), a missed call seen as it came in (a list that shows it on
    /// screen), or a summary once no text is unread gets no notice.
    private func post(_ notices: [PhoneNotice], followRead: Bool) {
        if followRead || !notices.isEmpty { followReadState() }
        var skipped: [String: Int] = [:]
        for n in notices {
            guard store.needsPosting(n) else {
                switch n {
                case .message: skipped["kind=sms reason=read", default: 0] += 1
                case .missedCall: skipped["kind=missed_call reason=seen", default: 0] += 1
                case .messageSummary: skipped["kind=sms_summary reason=none_unread", default: 0] += 1
                }
                continue
            }
            notify(n)
        }
        for (k, count) in skipped.sorted(by: { $0.key < $1.key }) { onLog?("NOTIFY not posted \(k) count=\(count)") }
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
                if connected { store.readState.sessionStarted() } // NF-3: before this session's call-log sync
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
            if connected { syncIfDue(); contactsProvider.startIfDue(); askThreadTargetRows() }
            followTextsSettled() // NF-3: the badge, once this session's SMS sync has ended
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
        store.clear() // NF-3's read marks too (PRIVACY_DATA_MAP C26)
        notifier.setBadge(0) { [weak self] in self?.store.readState.badgeNotShown() } // NF-3: the next pairing's waits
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
        pendingThreads.clear()
        threadTargetPresented = false
        threadTargetShown = nil
        threadRowsAsked.removeAll()
        shownText = ""
        threadSheetGone = nil
        threadRequest += 1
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
        presentThreadSoon() // NF-2: a tapped notice waited for this choice (review round 3, N5)
        followReadState() // NF-3: the screen under it is shown again, unless the call screen covers it
    }

    func cancelPhoneAppCall() {
        phoneAppCall = nil
        presentThreadSoon()
        followReadState() // NF-3: the screen under it is shown again
    }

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

    /// A received SMS's route (its conversation's token, its sender digest, its gateway id, the SIM it came in on); nil
    /// for other notices.
    private func route(for n: PhoneNotice) -> SmsNoticeRoute? {
        guard case .message(let id, let address, _) = n else { return nil }
        let t = address.isEmpty ? nil : tokens(create: true)
        let token = t?.token(address: address)
        let sender = t?.sender(address: address)
        let sim = store.messages[id]?.simRef ?? Data()
        return SmsNoticeRoute(kind: .message, conversation: token, sender: sender, messageID: id, simRef: sim)
            ?? SmsNoticeRoute(kind: .message, conversation: token, sender: sender, messageID: id, simRef: Data())
    }

    /// Where [run]'s reply goes, from what this iPhone knows now (`ConversationTokens.destination`): the text's row (held,
    /// or brought by the run's fetch), whether the gateway said it is gone, and only then the held addresses.
    private func destination(_ run: ReplyRun) -> ReplyDestination {
        guard let t = tokens(create: false) else { return .unknown }
        let row = store.messages[run.route.messageID] ?? run.fetchedRow
        return t.destination(for: run.route, row: row, rowGone: run.fetchAnswered && row == nil,
                             held: store.messages.values.map(\.address))
    }

    /// The name for a reply notice's title: of exactly the sender when this iPhone knows the address, else none.
    private func replyName(_ route: SmsNoticeRoute) -> String? {
        guard let t = tokens(create: false),
              case .address(let a) = t.destination(for: route, row: store.messages[route.messageID], rowGone: true,
                                                    held: store.messages.values.map(\.address)) else { return nil }
        return displayName(a)
    }

    /// A Reply from an SMS notice (`NoticeActions.reply`, under a background task). The plan (`ReplyPlan`) waits a bounded
    /// time for the session, the Android phone's status and exactly the sender's address, then at most one `sms_send`
    /// goes out on the SIM the text came in on, through the composer's path, and it waits a bounded time for the sent
    /// report. A reply not sent or not confirmed gets a notice with the draft, posted before this returns (and so before
    /// the background task ends). A repeated delivery of the same response sends nothing. Log: the action and the
    /// outcome class only.
    func reply(_ route: SmsNoticeRoute, requestID: String, actionID: String, delivered: Date, text: String) async {
        guard replyDedupe.claim(requestID: requestID, actionID: actionID, delivered: delivered, route: route,
                                text: text) else {
            return await endReply(.duplicate, route, text)
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return await endReply(.emptyText, route, text) }
        let run = ReplyRun(plan: ReplyPlan(startedMs: replyClockMs(), noticeSim: route.simRef, pairing: pairingGeneration),
                           route: route, text: text)
        replyRuns.append(run)
        defer { replyRuns.removeAll { $0 === run } }
        while true {
            // From `next` to the submit is one main-actor step (no wait in between): an expiry (`expireReplies`, which
            // finishes the plan) or an Unpair can never come between the plan's decision and the send.
            let op = run.plan.operationID.flatMap { commands.operations[$0] }
            let facts = ReplyPlan.Facts(pairing: pairingGeneration, connected: commands.connected,
                                        statusKnown: commands.deviceStatus != nil,
                                        destination: run.plan.operationID == nil ? destination(run) : .unknown,
                                        sims: sims.map(\.simRef), phase: op?.phase, segmentsSent: op?.segmentsSent ?? 0)
            switch run.plan.next(nowMs: replyClockMs(), facts: facts) {
            case .wait(let until):
                await waitForChange(untilMs: until)
            case .fetchMessage:
                run.fetch = commands.requestFetch(.sms, ranges: [route.messageID...route.messageID], pageSize: 1)
            case .send(let to, let sim):
                let result = submitMessage(to: to, body: text, sim: sim)
                if case .finish(let o) = run.plan.sent(result, nowMs: replyClockMs()) {
                    if o == .sent { readReplied(run) }
                    return await endReply(o, route, text)
                }
            case .finish(let o):
                if o == .sent { readReplied(run) } // NF-3, also after an expiry: the Android phone reported it sent
                if run.endedByExpiry { return } // logged, and its notice handed over, by `expireReplies`
                return await endReply(o, route, text)
            }
        }
    }

    /// NF-2: iOS is about to end a reply's background time (`BackgroundTask`'s expiry handler, on the main actor). Every
    /// reply under way ends now, in this call, so none is sent after it; which notice each gets is the plan's
    /// (`ReplyPlan.expire`: "Not sent" before the hand-over, "Not confirmed" after it). Each notice is handed to
    /// Notification Center in this call too (`LocalNotifier.addReply`: no task, no wait in between, review round 3 N2);
    /// [handedOver] runs once Notification Center has them all (at once when there are none).
    func expireReplies(handedOver: @escaping @MainActor @Sendable () -> Void) {
        var notices: [(ReplyOutcome.Notice, SmsNoticeRoute, String)] = []
        for run in replyRuns {
            let op = run.plan.operationID.flatMap { commands.operations[$0] }
            guard let o = run.plan.expire(phase: op?.phase, segmentsSent: op?.segmentsSent ?? 0) else { continue }
            run.endedByExpiry = true
            onLog?("NOTIFY action=reply outcome=\(o.rawValue)")
            if o.notice != .none { notices.append((o.notice, run.route, run.text)) }
        }
        wakeReplies()
        guard !notices.isEmpty else { return handedOver() }
        let countdown = NoticeCountdown(notices.count, done: handedOver)
        for (notice, route, text) in notices {
            notifier.addReply(notice, route: route, name: replyName(route), draft: text) { _ in countdown.tick() }
        }
    }

    /// Logs the outcome class and, when the person must know, posts the reply's notice; returns once it is posted.
    private func endReply(_ outcome: ReplyOutcome, _ route: SmsNoticeRoute, _ text: String) async {
        onLog?("NOTIFY action=reply outcome=\(outcome.rawValue)")
        guard outcome.notice != .none else { return }
        await notifier.postReply(outcome.notice, route: route, name: replyName(route), draft: text)
    }

    /// A reply's one-row fetch answered: with its row, or without it (the gateway's word that the row is gone).
    private func noteReplyFetch(_ e: SCv1_Envelope) {
        guard case .smsPage(let page)? = e.body, !e.correlationID.isEmpty else { return }
        for run in replyRuns where run.fetch == e.correlationID {
            run.fetchAnswered = true
            run.fetchedRow = page.messages.first { $0.id == run.route.messageID }
        }
    }

    /// Milliseconds on the replies' clock (`replyClockOrigin`), which counts sleep.
    private func replyClockMs() -> UInt64 {
        let (seconds, attoseconds) = replyClockOrigin.duration(to: ContinuousClock.now).components
        return UInt64(max(0, seconds)) * 1_000 + UInt64(max(0, attoseconds)) / 1_000_000_000_000_000
    }

    /// Until the client or the store changes (`commandsChanged`), an expiry, or [untilMs] (the replies' clock) passes:
    /// one timer per wait (on the same clock), cancelled when the wait ends, so nothing runs past the plan's bound.
    private func waitForChange(untilMs: UInt64) async {
        let now = replyClockMs()
        let delay = untilMs > now ? untilMs - now : 0
        let timer = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(Int64(delay)), clock: .continuous) } catch { return }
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

    /// A tap on an SMS, "Not sent" or "Not confirmed" notice ([identifier]): its conversation over the session screen,
    /// with a "Not sent" draft in the composer (a "Not confirmed" draft as text only). The tap joins the queue
    /// (`PendingThreads`): it never replaces an earlier tap's target, and when the queue is full the oldest target not
    /// on screen goes back to Notification Center with its draft (review round 4: never the sheet on screen). A tap on
    /// the draft notice of a target still in the queue (posted at the background) only brings its sheet back.
    /// While no open sheet of these screens holds the person's input, each one closes (`presentationsCleared`: the call
    /// screen, whose call goes on, an empty composer, the scanner, the Unpair dialog, a thread sheet with nothing typed).
    /// While one does (a composer or a forward with text, also one opened from a thread sheet; a typed USSD code; a thread
    /// sheet with a draft), nothing closes (review round 4), and a Phone-app call waiting for its SIM stays too: the
    /// thread's sheet comes up once they have closed.
    private func openThread(_ route: SmsNoticeRoute, identifier: String, draft: String, title: String, subtitle: String) {
        if !identifier.isEmpty, pendingThreads.targets.contains(where: { $0.noticeID == identifier }) {
            return presentThreadSoon()
        }
        let noticeID = route.kind == .notSent && !identifier.isEmpty ? identifier
            : NotificationRoutes.notSentIdentifier(messageID: route.messageID, nonce: UInt32.random(in: 0...UInt32.max))
        let target = ThreadTarget(route: route, noticeID: noticeID, draft: draft, title: title, subtitle: subtitle)
        if let left = pendingThreads.add(target, keeping: threadTargetShown) {
            threadRowsAsked.remove(left.id)
            postThreadAgain(left, draft: left.draft)
        }
        let open: String
        switch threadOpen(for: target) {
        case .thread: open = "found"
        case .unmatched: open = "unmatched"
        case .waiting: open = "waiting"
        case .unconfirmed: open = "unconfirmed"
        }
        onLog?("NOTIFY action=open outcome=\(open) pending=\(pendingThreads.targets.count)")
        askThreadTargetRows()
        if !presentations.values.contains(true) { presentationsCleared += 1 }
        presentThreadSoon()
    }

    /// The head's sheet is asked for after `threadTargetDelayMs` (the closing sheets' animation), if nothing holds the
    /// screen then.
    private func presentThreadSoon(attempt: Int = 0) {
        guard !pendingThreads.isEmpty else { return }
        threadRequest += 1
        let request = threadRequest
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Self.threadTargetDelayMs))
            guard let self, request == self.threadRequest else { return }
            self.presentThread(attempt: attempt)
        }
    }

    /// A sheet of these screens is open (`heldInput`), or a Phone-app call waits for its SIM.
    private var threadScreenBusy: Bool { !presentations.isEmpty || phoneAppCall != nil }

    private func presentThread(attempt: Int) {
        guard let head = pendingThreads.head, threadTargetShown == nil, !threadScreenBusy else { return }
        threadTargetPresented = true
        // Checked once more: a request SwiftUI did not show (a sheet was still closing) is made again, a few times.
        threadRequest += 1
        let request = threadRequest
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Self.threadTargetDelayMs))
            guard let self, request == self.threadRequest, self.threadTargetShown != head.id,
                  self.pendingThreads.head?.id == head.id else { return }
            self.threadTargetPresented = false
            if attempt + 1 < Self.threadTargetAttempts { self.presentThreadSoon(attempt: attempt + 1) }
            // Else it stays pending: asked for again when a sheet closes or a notice is tapped, and its draft goes back
            // to Notification Center if the app goes to the background first.
        }
    }

    /// The thread's sheet of [id] appeared, with [text] in its composer (or its draft shown as text): from now on only
    /// closing that sheet may drop the target. An appearance after the request was withdrawn (a retry) does not count.
    func threadTargetAppeared(_ id: UUID, text: String) {
        guard threadTargetPresented, pendingThreads.head?.id == id else { return }
        threadTargetShown = id
        threadSheetGone = nil
        shownText = text
    }

    /// The text of the shown sheet changed. Sent (empty): its draft notice, if one was posted at the background, goes.
    func threadTyped(_ id: UUID, _ text: String) {
        guard threadTargetShown == id else { return }
        shownText = text
        if text.isEmpty, let t = pendingThreads.head, t.id == id { notifier.removeReply(identifier: t.noticeID) }
    }

    /// The thread's sheet is to close (its Close button, a swipe, or a tap while nothing holds input).
    func dismissThreadSheet() {
        threadTargetPresented = false
        if let id = threadSheetGone, id == threadTargetShown { threadSheetClosed(id) }
    }

    /// The sheet of [id] closed (its content disappeared). Only that target leaves, only if its sheet had been shown,
    /// and only once the person closed it (`dismissThreadSheet`, in either order): a retry, an eviction or a child sheet
    /// over it never removes one (review round 4). Its draft notice, if any, goes; the next one comes up.
    func threadSheetClosed(_ id: UUID) {
        guard threadTargetShown == id else { return }
        if threadTargetPresented { threadSheetGone = id; return } // still asked for: settled by what comes next
        threadSheetGone = nil
        if let t = pendingThreads.targets.first(where: { $0.id == id }) { notifier.removeReply(identifier: t.noticeID) }
        pendingThreads.remove(id)
        threadRowsAsked.remove(id)
        threadTargetShown = nil
        threadTargetPresented = false
        shownText = ""
        presentThreadSoon()
    }

    /// A sheet of these screens appeared, or its input changed (`heldInput`).
    func presentationOpened(_ id: UUID, holdsInput: Bool) {
        presentations[id] = holdsInput
        screensHidden() // NF-3: a thread it covers is opened again when it closes
    }

    /// A sheet of these screens closed: a waiting thread may come up. NF-3: a screen it covered is shown again.
    func presentationClosed(_ id: UUID) {
        presentations[id] = nil
        presentThreadSoon()
        followReadState()
    }

    /// The app's scene went to the background (`SimCompanionApp`). A target whose sheet has not been shown leaves the
    /// queue and its draft goes back to Notification Center (N4); the shown sheet's text, if any, is posted as its draft
    /// notice (review round 4), removed again when the app comes back with that sheet still shown. A draft is never only
    /// in memory while iOS may end the app.
    func sceneEnteredBackground() {
        let left = pendingThreads.leaveUnshown(keeping: threadTargetShown)
        if threadTargetShown == nil { threadTargetPresented = false }
        threadRowsAsked = threadRowsAsked.filter { id in pendingThreads.targets.contains { $0.id == id } }
        for t in left { postThreadAgain(t, draft: t.draft) }
        if let t = pendingThreads.head, t.id == threadTargetShown, !shownText.isEmpty { postThreadAgain(t, draft: shownText) }
    }

    /// The app's scene is active again: the shown sheet's draft notice goes (the sheet holds the text). NF-3: the threads
    /// and the missed-calls lists on screen count as opened now.
    func sceneBecameActive() {
        if let t = pendingThreads.head, t.id == threadTargetShown { notifier.removeReply(identifier: t.noticeID) }
        readScreens = []
        followReadState()
    }

    /// [t]'s draft goes to Notification Center under the target's one identifier (`sms-reply-…`, no category, the
    /// route's user info with its reply class): a reply notice's own title and subtitle, so its class stays what the
    /// person saw; a received SMS's thread as "Not sent" (nothing was sent). Nothing is sent.
    private func postThreadAgain(_ t: ThreadTarget, draft: String) {
        guard !draft.isEmpty else { return }
        let route = t.route.kind == .notSent ? t.route : t.route.reply(.notSent)
        notifier.repostReply(identifier: t.noticeID, title: t.title, subtitle: t.subtitle, route: route,
                             name: replyName(route), draft: draft)
        onLog?("NOTIFY action=open outcome=posted_again")
    }

    /// Where [target]'s sheet opens (`ConversationTokens.threadOpen`): exactly the sender's address, never a
    /// look-alike's (review round 3, N1).
    func threadOpen(for target: ThreadTarget) -> ThreadOpen {
        guard let t = tokens(create: false) else { return target.route.replyClass == .unconfirmed ? .unconfirmed : .unmatched }
        return t.threadOpen(for: target.route, row: store.messages[target.route.messageID],
                            held: store.messages.values.map(\.address), conversations: store.conversations)
    }

    /// A tapped notice whose text is not held (iOS ended the app since): its row is asked once.
    private func askThreadTargetRows() {
        guard commands.connected else { return }
        for t in pendingThreads.targets where !threadRowsAsked.contains(t.id) && store.messages[t.route.messageID] == nil {
            let id = t.route.messageID
            if commands.requestFetch(.sms, ranges: [id...id], pageSize: 1) != nil { threadRowsAsked.insert(t.id) }
        }
    }

    // MARK: NF-3: read state and the app icon badge

    /// The threads and the missed-calls lists on screen, counted by `ShownScreens`: the development views (`ThreadView`,
    /// `RecentsList`) and the product shell's (`ShellReadScreens`, through `LiveShellSource`: its threads, its Recents
    /// with the call log or its own list of missed calls), in the same counts. Memory only.
    @ObservationIgnored private var screens = ShownScreens()
    /// The threads read as shown at the last `followReadState`: one shown again after that (reopened, uncovered, the
    /// app back in front) has its notices of texts not held removed again.
    @ObservationIgnored private var readScreens: Set<String> = []

    /// The threads and the missed-calls lists shown now: only with the app in front, and only while nothing covers them
    /// (`ShownScreens`): an open sheet of these screens (`heldInput`: a composer, the USSD sheet, the call screen, the
    /// scanner, a tapped notice's sheet), the call screen about to come up (also the shell's, whose cover follows the
    /// same request), or a Phone-app call's SIM choice. The shell's own sheets hide its screens (`ShellReadScreens`).
    private func shownNow() -> (threads: Set<String>, lists: Set<MissedCallsList>) {
        guard UIApplication.shared.applicationState == .active else { return ([], []) }
        let callScreen = showCallScreen && (screenCall != nil || dialingNumber != nil) // `CallScreenPresenter`'s rule
        let covering = presentations.count + (phoneAppCall == nil ? 0 : 1) + (callScreen ? 1 : 0)
        return (screens.visibleThreads(covering: covering), screens.visibleMissedLists(covering: covering))
    }

    /// [screen] appeared (a thread, in a list's navigation or a tapped notice's sheet, or a list of missed calls), in the
    /// development views or in the product shell: once shown, a thread's texts are read and its notices go; a list's
    /// missed calls are seen and their notices go.
    func screenAppeared(_ screen: ReadScreen) {
        screens.appeared(screen)
        followReadState()
    }

    func screenDisappeared(_ screen: ReadScreen) {
        screens.disappeared(screen)
        screensHidden()
    }

    /// The development `ThreadView` of conversation [id] appeared ([inNoticeSheet]: in a tapped notice's sheet, NF-2).
    func threadAppeared(_ id: String, inNoticeSheet: Bool) {
        screenAppeared(.thread(id, inNoticeSheet: inNoticeSheet))
    }

    func threadDisappeared(_ id: String, inNoticeSheet: Bool) {
        screenDisappeared(.thread(id, inNoticeSheet: inNoticeSheet))
    }

    /// The development `RecentsList` appeared: the call log's list. With no call log served it shows no missed call,
    /// and sees none (owner decision D38 item 3: the shell's list of their own shows them).
    func recentsAppeared() {
        screenAppeared(.missedCalls(.callLog))
    }

    func recentsDisappeared() {
        screenDisappeared(.missedCalls(.callLog))
    }

    /// NF-3: the threads no longer shown (gone, or covered) count as opened again when shown again: a thread's notices
    /// go again (`readScreens`).
    private func screensHidden() {
        readScreens.formIntersection(shownNow().threads)
    }

    /// Badges were allowed (`LocalNotifier.onAuthorized`): the badge is set again, whatever was set before.
    private func badgeAllowed() {
        store.readState.badgeNotShown()
        followReadState()
    }

    /// NF-2's Reply went out (the Android phone reported it sent): the conversation of the text replied to is read up
    /// to it (`ReadState.replied`), from its row held or brought by the reply's fetch.
    private func readReplied(_ run: ReplyRun) {
        guard let m = store.messages[run.route.messageID] ?? run.fetchedRow else { return }
        store.readState.replied(to: m)
        followReadState()
    }

    /// Conversation [id]'s delivered text notices go (`ReadNotices.conversation`): those of its held texts, wherever
    /// they were posted. A text not held keeps its notice until it is held and read (the sweep). Never a draft notice
    /// (`sms-reply-…`).
    private func removeConversationNotices(_ id: String) {
        let held = store.receivedIDs(conversation: id)
        notifier.removeDelivered(kind: "sms_read") { ReadNotices.conversation($0, held: held) }
    }

    /// The read state follows the screens and the store (`ConversationStore.refreshReadState`): the threads shown are
    /// read, the missed calls the lists shown show are seen (`ReadState.missedCallsSeen(in:)`), the notices of what was
    /// read or seen go, the badge is set when it changed (once the texts can be counted), and the screens redraw.
    @discardableResult
    private func followReadState() -> ReadState.Refresh {
        let shown = shownNow()
        let r = store.refreshReadState(visible: shown.threads, missedLists: shown.lists)
        for id in shown.threads.subtracting(readScreens).sorted() { removeConversationNotices(id) }
        readScreens = shown.threads
        notifier.removeTexts(r.read)
        if !r.callsSeen.isEmpty {
            onLog?("PHONE missed calls seen count=\(r.callsSeen.count)")
            notifier.removeNotices(ReadNotices.missedCalls(r.callsSeen), kind: "missed_call")
        }
        if !r.read.isEmpty, r.counts.unreadTexts == 0 { sweepReadNotices() } // the last unread one: the summary goes too
        if let b = r.badge {
            // Not shown (an error): the next refresh sets it again; not at once, which an error that stays repeats.
            notifier.setBadge(b) { [weak self] in self?.store.readState.badgeNotShown() }
        }
        version += 1
        return r
    }

    /// Once this session's SMS sync has ended (`ReadState.textsCountable`: its last page came, never at the page cap nor
    /// after a refusal), the texts can be counted from: the badge is set from then on, and the notices of texts read
    /// meanwhile go.
    private func followTextsSettled() {
        guard !store.readState.textsKnown, ReadState.textsCountable(commands) else { return }
        store.readState.textsSettled()
        let r = followReadState()
        onLog?("PHONE read state settled unread_texts=\(r.counts.unreadTexts) unseen_missed=\(r.counts.unseenMissedCalls)")
        sweepReadNotices()
    }

    /// The delivered notices of held texts read (on the Android phone, or here) go (`ReadNotices.sweep`), and the summary
    /// of recovered texts once none is unread.
    private func sweepReadNotices() {
        notifier.removeDelivered(kind: "sms_read") { [weak self] delivered in
            guard let self else { return [] }
            let noneUnread = self.store.readState.textsKnown && self.store.badgeCounts.unreadTexts == 0
            return ReadNotices.sweep(delivered, isRead: { self.store.receivedRead($0) }, noneUnread: noneUnread)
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
        contactsProvider.refresh()
    }

    private func syncIfDue(force: Bool = false) {
        // First the SMS rows above the notice mark, once per session, so they come before any cursor page of this round
        // (MESSAGES.md §5.3; the store holds a cursor sync's recovery while this fetch is under way). A fetch that can
        // ask nothing more in this session ends here and returns what it found.
        let ended = store.fetchGapIfDue(client: commands)
        post(ended, followRead: false)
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
            if !window.request(d, client: commands, wallMs: wall) {
                pacer.notSent(d)
            } else if d == .callLog {
                store.readState.callLogRequested() // NF-3: the missed calls whose rows this sync reads
            }
        }
    }
}

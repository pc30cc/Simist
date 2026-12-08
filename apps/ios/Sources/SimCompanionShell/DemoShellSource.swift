// Where the product shell's data and actions come from (D17-UI-PLAN.md sections 2 and 4): the live Android phone
// (`LiveShellSource`, App target, DEBUG only, over `CompanionLinkService.shared.session` and its `PhoneCenter`; U7) or
// the sample phone (`DemoShellSource`, here).
//
// The sample phone has no command path (section 4, rule 6; COPY-RULES.md section 6):
// - Its initializer takes only a time, a text lookup and how the app's views see its store change
//   (`SampleStoreChanges`): no `CommandClient`, no `PhoneCenter`, no CallKit, no notifier, no link. Its data is
//   `DemoDataset` in a separate memory-only `ConversationStore`.
// - Every action that would call, send, delete or forget does nothing and says so ("Sample phone: nothing was sent").
//   The store is never changed by an action.
// - Everything it shows is flagged as sample (`isSample`): rows, the feature context and the banner.
// - NF-3 (owner decision D38): its thread and Recents screens read and see as the live phone's do, in its own made-up
//   store and in memory only. A screen's report as it appears (`ShellReadScreens`) goes to the same
//   `ConversationStore.refreshReadState` that the live phone's `PhoneCenter` calls: a thread shown reads its
//   conversation's made-up texts (the row's unread count, the Unread filter and the Messages tab's badge follow), and
//   the call log's Recents shown sees the made-up missed call its sync listed. Nothing is stored (memory-only read
//   marks), and nothing reaches the live phone's read state, its notices or the app icon badge (the live phone's
//   only). The read state lasts as long as this source: a new sample phone (switching back to it, a relaunch) starts
//   from the made-up store's unread texts and missed call again.
// - An emergency number goes to this iPhone's own Phone app in both modes, before any source sees it.
//
// The live link keeps running underneath the sample phone, so a real call can come in. A live call leaves the sample
// phone (`LiveCallRule`): the real call screen and its return banner never sit under the sample banner, and the
// in-app sample call preview is refused while a live call exists.

import Foundation
import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol

/// Something the user asks the shell to do.
public enum ShellAction: Equatable, Sendable {
    /// Place a call through the Android phone ([sim]: nil for its default).
    case call(number: String, sim: Data?)
    /// Send a text through the Android phone.
    case sendText(to: String, body: String, sim: Data?)
    /// "Delete copies from this iPhone" (Settings: Copied data).
    case deleteCopies
    /// "Forget this phone" (Settings: Android phone).
    case forgetPhone
    /// Pull to refresh.
    case refresh
    /// "Load older messages".
    case loadOlderMessages
}

/// What came of an action.
public enum ShellActionOutcome: Equatable, Sendable {
    /// Handed to the live Android phone's path; its progress and outcome show there (`PhoneCenter`).
    case handedOver
    /// The sample phone did nothing; the toast says so.
    case sampleNothingDone(ShellKey)
    /// An emergency number: open this iPhone's own Phone app with this `tel:` URL (iOS asks to confirm); the message
    /// stays even if iOS refuses.
    case useOwnPhoneApp(url: String, message: ShellKey)
    /// Not offered now, with the reason.
    case unavailable(ShellKey?)
    /// Nothing to do (the sample phone has nothing to refresh or page).
    case ignored
}

/// The data and actions behind the shell's screens. `@MainActor`: the live source reads `PhoneCenter` and
/// `LinkSessionModel`, which are main-actor state. Every source takes the NF-3 reports of the shell's screens
/// (`ShellReadSink`): the live phone's read state follows them; the sample phone's made-up store follows them by the
/// same rule, in memory only.
@MainActor
public protocol ShellSource: ShellReadSink {
    /// The sample phone (made-up data, no command path).
    var isSample: Bool { get }
    /// Messages, call history and contacts this iPhone holds.
    var store: ConversationStore { get }
    /// The Android phone's last status; nil before the first one.
    var deviceStatus: SCv1_DeviceStatus? { get }
    /// The link pill.
    var badge: LinkBadge { get }
    /// What every feature shows.
    var featureContext: FeatureContext { get }
    /// Performs an action. Callers go through `call(_:sim:)` for calls, so an emergency number never gets here.
    func perform(_ action: ShellAction) -> ShellActionOutcome
    /// The last refusal or failure of an action started on the shell's screens (live: `PhoneCenter.lastIssue`); never
    /// any for the sample phone, which does nothing.
    var lastIssue: CommandIssue? { get }
    /// A message's delivery status: from this iPhone's operation for it (live), else from the Android phone's box
    /// (`DeliveryStatus.of`): an own message without its operation is never shown as sent.
    func deliveryStatus(_ item: ThreadItem) -> DeliveryStatus
    /// The last row of the conversation list ("Load older messages" and its states); nil without one (the sample
    /// phone, or no live list to page: not linked, or messages not shared).
    var olderFooter: OlderFooter? { get }
    /// The last measured round trip to the Android phone in milliseconds (Help's connection check); nil without one
    /// (never for the sample phone, which has no link).
    var roundTripMs: Double? { get }
    /// Whether "Delete copies from this iPhone" may run now (`DeleteCopies`); the sample phone deletes nothing and says
    /// so when asked.
    var deleteCopies: DeleteCopiesDecision { get }
    /// When a refusal of "Delete copies" ends by itself (`DeleteCopies.recheck`), so Copied data redraws then; nil when
    /// nothing in flight holds it (the sample phone never).
    var deleteCopiesRecheck: DeleteCopiesRecheck? { get }
    /// The copies a D22 switch puts outside this app's memory (`CopiesOutsideApp`); none for the sample phone.
    var copiesOutsideApp: CopiesOutsideApp { get }
}

extension ShellSource {
    public var lastIssue: CommandIssue? { nil }

    public func deliveryStatus(_ item: ThreadItem) -> DeliveryStatus { DeliveryStatus.of(item, operation: nil) }

    public var olderFooter: OlderFooter? { nil }

    public var roundTripMs: Double? { nil }

    public var deleteCopies: DeleteCopiesDecision { .allowed(refreshAfter: false) }

    public var deleteCopiesRecheck: DeleteCopiesRecheck? { nil }

    public var copiesOutsideApp: CopiesOutsideApp { .none }

    /// The Android phone card.
    public var card: GatewayCard { GatewayCard.of(deviceStatus) }

    /// The presenters' context. [region]: ISO 3166 code for number formatting (the iPhone's region).
    public func listContext(region: String?) -> ListContext {
        let store = self.store
        return ListContext(sample: isSample, features: featureContext, sims: deviceStatus?.sims ?? [], region: region,
                           name: { store.name(for: $0) })
    }

    /// Places a call, unless [number] is an emergency number: that goes to this iPhone's own Phone app, never to the
    /// Android phone, in the sample phone too (`EmergencyNumbers`, COPY-RULES.md section 8).
    public func call(_ number: String, sim: Data?) -> ShellActionOutcome {
        if EmergencyNumbers.route(number) == .system {
            return .useOwnPhoneApp(url: EmergencyNumbers.systemDialURL(number), message: .emergencyUseOwnPhoneApp)
        }
        return perform(.call(number: number, sim: sim))
    }
}

/// How the app's views see the sample phone's made-up store change (NF-3: a text read, a missed call seen). The app's is
/// an observable counter (Observation stays in App/SimCompanion/Shell), read with the store and bumped after a change,
/// as `LiveShellSource.store` reads `PhoneCenter.version`; tests count.
@MainActor
public protocol SampleStoreChanges: AnyObject {
    /// A view reads the store: it is drawn again after the next `changed()`.
    func read()
    /// The store's read state changed.
    func changed()
}

/// The sample phone.
@MainActor
public final class DemoShellSource: ShellSource {
    public let isSample = true
    public let dataset: DemoDataset
    /// The made-up store (`DemoDataset.makeStore`), memory only; its read state follows the screens shown (NF-3).
    private let madeUpStore: ConversationStore
    private let changes: (any SampleStoreChanges)?

    /// [nowMs]: the wall clock when the sample phone opens (ms since 1970); [text]: the Shell table lookup; [changes]: how
    /// the app's views see the store change (nil: nobody is told).
    public init(nowMs: UInt64, text: (ShellKey) -> String, changes: (any SampleStoreChanges)? = nil) {
        dataset = DemoDataset(nowMs: nowMs, text: text)
        madeUpStore = dataset.makeStore()
        self.changes = changes
    }

    /// The made-up store. A view that reads it is drawn again once its read state has changed (`changes`).
    public var store: ConversationStore {
        changes?.read()
        return madeUpStore
    }

    public var deviceStatus: SCv1_DeviceStatus? { dataset.deviceStatus }

    /// "Sample phone", never "Linked": the sample phone cannot see the real link or the saved pairing (review U3-R3).
    public var badge: LinkBadge { .sample }

    public var featureContext: FeatureContext {
        isSample ? .sample : .live(linked: false, served: nil)
    }

    /// The sample banner ("Sample phone · made-up data", with Exit); it cannot be dismissed while in the sample phone.
    public var banner: SampleBanner? { isSample ? SampleBanner() : nil }

    /// The reports of the shell's screens kept at most (the newest).
    public static let maxReadReports = 64
    /// The NF-3 reports of the shell's thread and Recents screens (`ShellReadScreens`), the newest last.
    public private(set) var readReports: [ShellReadReport] = []

    /// Notes the report and, for a screen that appears ([shown]), follows the live phone's rule in the made-up store:
    /// `ConversationStore.refreshReadState`, which `PhoneCenter` calls when a screen appears. A thread reads every
    /// made-up text of its conversation and no other; a list of missed calls sees the calls it shows (the call log's:
    /// those its sync listed; the list of their own: every one, owner decision D38 item 3). A screen going reads
    /// nothing, and a screen under one of the shell's sheets is told gone (`ShellReadScreens`). The badge the refresh
    /// returns is never set: the app icon badge is the live phone's. Unlike `PhoneCenter`, it does not ask whether the
    /// app is in front: nothing comes into the made-up store later, so what a screen shows is read as it appears.
    public func readScreen(_ screen: ReadScreen, shown: Bool) {
        readReports.append(ShellReadReport(screen: screen, shown: shown))
        if readReports.count > Self.maxReadReports { readReports.removeFirst(readReports.count - Self.maxReadReports) }
        guard shown else { return } // read as it appears, as the live phone reads
        let before = madeUpStore.badgeCounts
        let after: BadgeCounts
        switch screen {
        case .thread(let id, _): after = madeUpStore.refreshReadState(visible: [id], missedLists: []).counts
        case .missedCalls(let list): after = madeUpStore.refreshReadState(visible: [], missedLists: [list]).counts
        }
        if after != before { changes?.changed() } // the rows, the filters and the tab badge are drawn again
    }

    public func perform(_ action: ShellAction) -> ShellActionOutcome {
        guard isSample else { return .unavailable(nil) } // no command path, whatever the flag says
        switch action {
        case .call: return .sampleNothingDone(.sampleNoCall)
        case .sendText: return .sampleNothingDone(.sampleNothingSent)
        case .deleteCopies, .forgetPhone: return .sampleNothingDone(.sampleNothingDeleted)
        case .refresh, .loadOlderMessages: return .ignored
        }
    }
}

/// One report of a shell screen to its source (`ShellReadSink.readScreen`), as the sample phone notes it.
public struct ShellReadReport: Equatable, Sendable {
    public let screen: ReadScreen
    public let shown: Bool

    public init(screen: ReadScreen, shown: Bool) {
        self.screen = screen
        self.shown = shown
    }
}

/// The banner on every tab and sheet of the sample phone (COPY-RULES.md section 6).
public struct SampleBanner: Equatable, Sendable {
    public let text: ShellKey = .sampleBanner
    public let accessibilityLabel: ShellKey = .sampleBannerAccessibility
    public let exit: ShellKey = .sampleExit
    /// Never dismissible while the sample phone is open.
    public let dismissible = false

    public init() {}
}

/// A live call and the sample phone (D17-UI-PLAN.md section 4, rule 6).
public enum LiveCallRule {
    /// Whether a live call is on screen: `PhoneCenter.screenCall != nil` or `dialingNumber != nil`.
    public static func liveCallShown(screenCall: Bool, dialing: Bool) -> Bool { screenCall || dialing }

    /// The shell's mode once [liveCallShown] is known: a live call leaves the sample phone for the live shell, so the
    /// real call screen and its return banner are never under the sample banner.
    public static func mode(_ current: ShellMode, liveCallShown: Bool) -> ShellMode {
        liveCallShown ? .live : current
    }

    /// Whether the in-app sample call preview may open; refused (with this reason) while a live call exists.
    public static func samplePreview(liveCallShown: Bool) -> ActionState {
        liveCallShown ? .unavailable(.samplePreviewDuringCall) : .available
    }
}

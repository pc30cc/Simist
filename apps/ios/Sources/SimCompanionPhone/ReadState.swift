// NF-3 (docs/product/NATIVE-FEEL.md): read state on the iPhone and the app icon badge. The pure part, host-tested: the
// iPhone's read marks, the badge's arithmetic and when it can be set, which missed calls each list can show (the call
// log's, or the product shell's list of its own when no call log is served: owner decision D38 item 3), which notices go
// when a thread or a missed-calls list is shown or a text is read on the Android phone, which screens count as shown,
// and what Unpair clears. The app (`PhoneCenter`, `LocalNotifier`, the thread and Recents screens of the development
// views and of the product shell) only applies what these say.
//
// Unread is the conversation store's own notion (`ConversationStore`: a received text the Android phone has not marked
// read), less what was read on this iPhone. Missed calls are the store's `missed_call`s, less those seen here. Nothing
// here holds a number, a text or a name: the marks are the gateway's ids (its Android conversation id `thread_id`, its
// SMS row id, its call reference `call_ref`). Log words are counts only.

import Foundation
import SimCompanionCommands
import SimCompanionProtocol

/// What this iPhone keeps of its read state across launches (`ReadMarksFile`): gateway ids only.
public struct ReadMarks: Sendable {
    /// Android conversations with a mark at most; beyond it the one read longest ago goes, never the one just read.
    public static let maxThreads = 1_000
    /// Missed calls not seen here, at most (as `ConversationStore` keeps 50); the oldest go first.
    public static let maxUnseenCalls = 50

    /// Per Android conversation (the gateway's `thread_id`): the highest gateway SMS id held in it (received or sent)
    /// when it was last read on this iPhone. Every text of that conversation up to it is read here (as the Android
    /// phone's own "mark read up to an id").
    public private(set) var threads: [UInt64: UInt64] = [:]
    /// The conversations of `threads`, the one read longest ago first (the file keeps this order).
    public private(set) var order: [UInt64] = []
    /// Missed calls not seen on this iPhone yet (their `call_ref`, a random id of the gateway), oldest first.
    public var unseenCalls: [Data]

    /// [threads] are read in the order of their conversation ids (tests); `ReadMarksFile` reads them in its order.
    public init(threads: [UInt64: UInt64] = [:], unseenCalls: [Data] = []) {
        self.unseenCalls = unseenCalls
        for (t, through) in threads.sorted(by: { $0.key < $1.key }) { read(thread: t, through: through) }
    }

    public var isEmpty: Bool { threads.isEmpty && unseenCalls.isEmpty }

    /// [m] is covered by its conversation's mark (a text without an Android conversation id never is).
    public func covers(_ m: SCv1_SmsMessage) -> Bool {
        guard m.threadID != 0, let through = threads[m.threadID] else { return false }
        return m.id <= through
    }

    /// Conversation [thread] was read up to [id]: its mark is raised to [id] (never lowered), and it becomes the
    /// conversation read last, also when its mark stays. Beyond the bound the ones read longest ago go, never this one.
    /// Returns whether anything changed (the mark, or the order the file keeps).
    @discardableResult
    public mutating func read(thread: UInt64, through id: UInt64) -> Bool {
        guard thread != 0, id != 0 else { return false }
        let old = threads[thread]
        let raised = id > (old ?? 0)
        let last = order.last == thread
        guard raised || (old != nil && !last) else { return false }
        if raised { threads[thread] = id }
        if !last {
            order.removeAll { $0 == thread }
            order.append(thread)
        }
        if order.count > Self.maxThreads { // the one just read is last: never among these
            for k in order.prefix(order.count - Self.maxThreads) { threads[k] = nil }
            order.removeFirst(order.count - Self.maxThreads)
        }
        return true
    }

    /// A missed call not seen yet; one already there counts once. Returns whether it was added.
    @discardableResult
    public mutating func addUnseenCall(_ ref: Data) -> Bool {
        guard !ref.isEmpty, !unseenCalls.contains(ref) else { return false }
        unseenCalls.append(ref)
        if unseenCalls.count > Self.maxUnseenCalls { unseenCalls.removeFirst(unseenCalls.count - Self.maxUnseenCalls) }
        return true
    }

    /// The stored marks with what this process added before they could be read: the higher mark per conversation (the
    /// added ones read last), the missed calls of both (each once, the stored ones first), within the bounds.
    func merged(with added: ReadMarks) -> ReadMarks {
        var m = self
        for t in added.order { m.read(thread: t, through: added.threads[t] ?? 0) }
        for ref in added.unseenCalls { m.addUnseenCall(ref) }
        return m
    }
}

extension ReadMarks: Equatable {
    /// The marks and the calls; the order only decides what goes beyond the bound.
    public static func == (a: ReadMarks, b: ReadMarks) -> Bool {
        a.threads == b.threads && a.unseenCalls == b.unseenCalls
    }
}

/// What a `ReadMarksStore` found.
public enum ReadMarksLoad: Equatable, Sendable {
    /// No marks stored (never written, deleted at Unpair, or damaged: the next write replaces it).
    case none
    case marks(ReadMarks)
    /// The file is there but cannot be read now (before the first unlock after a restart): it is never replaced then.
    case unreadable
}

/// Where the marks are kept. The app keeps them in a file (`ReadMarksFile`); tests use memory.
public protocol ReadMarksStore: AnyObject {
    func load() -> ReadMarksLoad
    func save(_ marks: ReadMarks)
    func clear()
}

public final class MemoryReadMarksStore: ReadMarksStore {
    public private(set) var marks: ReadMarks?
    /// Stands for a file that is there but cannot be read (before the first unlock).
    public var unreadable = false
    public private(set) var saves = 0
    public private(set) var clears = 0

    public init(_ marks: ReadMarks? = nil) { self.marks = marks }

    public func load() -> ReadMarksLoad {
        if unreadable { return .unreadable }
        return marks.map { .marks($0) } ?? .none
    }

    public func save(_ marks: ReadMarks) {
        self.marks = marks
        saves += 1
    }

    public func clear() {
        marks = nil
        clears += 1
    }
}

/// The marks in a small file of the app's own container, next to the SMS notice mark and the notice key
/// (`SmsNoticeMarkFile`, `NoticeKeyFile`; same rules): written atomically, readable after the first unlock, excluded
/// from backups. A file that is there but cannot be read (before the first unlock) is never replaced: the marks made
/// meanwhile wait in memory and are merged once it can be read. Deleted at Unpair and when a new pairing is committed
/// (`ConversationStore.clear()`, from `PhoneCenter.clear()`), and by deleting the app.
public final class ReadMarksFile: ReadMarksStore {
    public static let name = "sc-read-marks-v1"
    static let version = 1

    private let directory: () -> URL?

    /// [directory]: where the file lives, asked at each use (Application Support in the app).
    public init(locating directory: @escaping () -> URL?) {
        self.directory = directory
    }

    /// A fixed directory (tests); nil: no file, so the marks live in memory only.
    public convenience init(directory: URL?) {
        self.init(locating: { directory })
    }

    /// The app's file: Application Support, like the SMS notice mark.
    public static func applicationSupport() -> ReadMarksFile {
        ReadMarksFile(locating: {
            try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil,
                                         create: true)
        })
    }

    public var url: URL? { directory()?.appendingPathComponent(Self.name, isDirectory: false) }

    private struct Stored: Codable {
        struct Thread: Codable {
            var t: UInt64
            var to: UInt64
        }
        var v: Int
        var threads: [Thread]
        var calls: [String]
    }

    public func load() -> ReadMarksLoad {
        guard let url else { return .none }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return FileManager.default.fileExists(atPath: url.path) ? .unreadable : .none
        }
        guard let s = try? JSONDecoder().decode(Stored.self, from: data), s.v == Self.version,
              s.threads.count <= ReadMarks.maxThreads, s.calls.count <= ReadMarks.maxUnseenCalls else { return .none }
        var marks = ReadMarks()
        for e in s.threads { marks.read(thread: e.t, through: e.to) } // in the file's order: raised longest ago first
        for h in s.calls {
            guard let ref = NotificationRoutes.unhex(h), !ref.isEmpty else { return .none }
            marks.addUnseenCall(ref)
        }
        return .marks(marks)
    }

    /// Empty marks delete the file. A write that cannot get its protection and backup exclusion leaves no file.
    public func save(_ marks: ReadMarks) {
        guard !marks.isEmpty else { return clear() }
        let stored = Stored(v: Self.version,
                            threads: marks.order.map { Stored.Thread(t: $0, to: marks.threads[$0] ?? 0) },
                            calls: marks.unseenCalls.map(NotificationRoutes.hex))
        guard let url, let data = try? JSONEncoder().encode(stored) else { return }
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        do {
            try data.write(to: url, options: options)
            #if canImport(Darwin)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true // set again after each write: an atomic write makes a new file
            var target = url
            try target.setResourceValues(values)
            #endif
        } catch {
            // Never keep marks that may be in a backup; without them a relaunch counts those texts unread again.
            try? FileManager.default.removeItem(at: url)
        }
    }

    public func clear() {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// The counts behind the app icon badge, and behind the tab badges of the UI shell later (D17: Messages, Phone).
public struct BadgeCounts: Equatable, Sendable {
    /// Received texts unread on the Android phone and not read on this iPhone (each gateway id once).
    public let unreadTexts: Int
    /// Missed calls reported by the gateway and not seen on this iPhone (each `call_ref` once).
    public let unseenMissedCalls: Int

    public init(unreadTexts: Int, unseenMissedCalls: Int) {
        self.unreadTexts = max(0, unreadTexts)
        self.unseenMissedCalls = max(0, unseenMissedCalls)
    }

    public static let zero = BadgeCounts(unreadTexts: 0, unseenMissedCalls: 0)

    /// The app icon's number: unread received texts plus unseen missed calls. Never negative (0 clears the badge).
    public var badge: Int {
        let (sum, overflow) = unreadTexts.addingReportingOverflow(unseenMissedCalls)
        return overflow ? Int.max : sum
    }
}

/// The iPhone's read state over the conversation store (`ConversationStore.readState`). Its marks persist through a
/// `ReadMarksStore`; the rest is memory only. Not thread-safe: the app uses it on the main actor.
public final class ReadState {
    /// The result of `refresh`: what the app does now.
    public struct Refresh: Equatable, Sendable {
        public let counts: BadgeCounts
        /// Received texts counted unread at the previous refresh that are read now (here, or on the Android phone: the
        /// read flag of a page or an event): their notices (`ReadNotices.texts`) go.
        public let read: [UInt64]
        /// Missed calls seen now (the missed-calls list open, and their calls in it): their notices go
        /// (`ReadNotices.missedCalls`).
        public let callsSeen: [Data]
        /// The app icon badge to set now; nil: leave it (not countable yet, or unchanged since the last one set).
        public let badge: Int?

        public init(counts: BadgeCounts, read: [UInt64], callsSeen: [Data], badge: Int?) {
            self.counts = counts
            self.read = read
            self.callsSeen = callsSeen
            self.badge = badge
        }
    }

    private let store: ReadMarksStore
    /// The marks as this process knows them: the stored ones once read, with what this process added.
    private var marks = ReadMarks()
    /// The stored marks have been read (or there were none). Until then nothing is written and no badge is set.
    private var loaded = false
    /// Received texts read here that no mark covers: those without an Android conversation id (`thread_id` 0), and
    /// those read before the store's texts could be counted from (`textsKnown`). Memory only.
    private var readHere: Set<UInt64> = []
    /// Android conversations read before the texts could be counted from: their marks rise once they can
    /// (`foldEarlyReads`), never over a text not shown; kept while a text read here lies above the mark.
    private var readEarly: Set<UInt64> = []
    /// Received texts counted unread at the last `refresh` (memory only).
    private var counted: Set<UInt64> = []
    /// Received texts new to this iPhone whose id a mark of this iPhone already covered (`arrived`): unread until their
    /// conversation is read again. Memory only.
    private var late: Set<UInt64> = []
    /// Unseen missed calls whose call the list can show (`callLogSynced`): only these are seen when the list is open.
    /// Memory only: after a relaunch the store's call log is empty until this process's sync brings it.
    private var listedCalls: Set<Data> = []
    /// Unseen missed calls whose call-log row the cursor sync under way reads (`callLogRequested`).
    private var requestedCalls: Set<Data> = []
    /// Missed calls noted in this session whose call-log row may not be written yet: no `dataset_changed` of the call log
    /// came since (`callLogChanged`, `sessionStarted`). Memory only: a call of an earlier process was written long ago.
    private var unwritten: Set<Data> = []
    /// The badge set last in this process; nil: none yet.
    private var shown: Int?
    /// The store's texts can be counted from (`textsSettled`), since the launch or the last `clear`.
    public private(set) var textsKnown = false

    public init(store: ReadMarksStore = MemoryReadMarksStore()) {
        self.store = store
    }

    /// Whether the stored marks are known (they are read now if they can be).
    public var marksKnown: Bool {
        prepare()
        return loaded
    }

    /// Reads the stored marks once they can be read. Before the first unlock the file cannot be read: it is asked again
    /// at the next use, and whatever this process marked meanwhile is merged in then.
    public func prepare() {
        guard !loaded else { return }
        switch store.load() {
        case .unreadable:
            return // never replaced while it cannot be read
        case .none:
            loaded = true
            if !marks.isEmpty { store.save(marks) }
        case .marks(let stored):
            loaded = true
            let all = stored.merged(with: marks)
            marks = all
            let reordered = all.order != stored.order // the order decides which conversation goes at the bound
            if all != stored || reordered { store.save(all) }
        }
    }

    private func save() {
        guard loaded else { return } // a file that cannot be read now is never replaced
        if marks.isEmpty { store.clear() } else { store.save(marks) }
    }

    /// Read on this iPhone: its conversation's mark covers it (and it did not come in late), or it was read in this
    /// process without a mark (`readHere`).
    public func isReadHere(_ m: SCv1_SmsMessage) -> Bool {
        (marks.covers(m) && !late.contains(m.id)) || readHere.contains(m.id)
    }

    /// A received text new to this iPhone comes into the store (`ConversationStore`: its `sms_event`, or the recovery of
    /// a sync or gap-fetch page, also one folded into the summary; never a text held before, nor one an earlier process
    /// knew). A mark that covers it was set without it (its event was lost and it came back late, below a text read
    /// here): it stays unread until its conversation is read again. Memory only: after a relaunch the mark covers it.
    public func arrived(_ m: SCv1_SmsMessage) {
        prepare()
        if m.box == .inbox, marks.covers(m) { late.insert(m.id) }
    }

    /// Counted unread: received, not marked read on the Android phone, not read here. Call `prepare()` first.
    public func isUnread(_ m: SCv1_SmsMessage) -> Bool {
        m.box == .inbox && !m.read && !isReadHere(m)
    }

    /// The person opened conversation [id] (`Conversation.id`), or it is on screen with the app in front: every text
    /// of it in [messages] is read here. Once the texts can be counted from (`textsKnown`: the store holds the sync's
    /// window), by its Android conversation, up to the highest gateway id held there; a later text of the conversation
    /// (a higher id) is unread again. Before that the store may lack texts below the ones shown (a tapped notice's row
    /// fetched alone while the sync pages up): only the texts held are read, in memory, and the marks rise later
    /// (`foldEarlyReads`). Returns whether anything changed.
    @discardableResult
    public func read(conversation id: String, in messages: some Sequence<SCv1_SmsMessage>) -> Bool {
        prepare()
        var highest: [UInt64: UInt64] = [:]
        var changed = false
        let early = !textsKnown // before the texts are known: no mark rises (`foldEarlyReads`)
        for m in messages where PhoneFormat.matchKey(m.address) == id {
            if late.remove(m.id) != nil { changed = true }
            if m.threadID == 0 || early {
                if m.box == .inbox, !m.read, readHere.insert(m.id).inserted { changed = true }
                if m.threadID != 0 { readEarly.insert(m.threadID) }
            } else {
                highest[m.threadID] = max(highest[m.threadID] ?? 0, m.id)
            }
        }
        var marked = false
        for (t, through) in highest.sorted(by: { $0.key < $1.key }) where marks.read(thread: t, through: through) {
            marked = true
        }
        if marked { save() }
        return changed || marked
    }

    /// NF-2's Reply to the received text [m] went out: its conversation is read up to it, as Messages marks a thread
    /// read when you reply; a later text stays unread. Before the texts are known, that text only (as an open), and
    /// the mark rises later (`foldEarlyReads`).
    public func replied(to m: SCv1_SmsMessage) {
        prepare()
        guard m.box == .inbox else { return }
        late.remove(m.id) // a text that came in late, replied to: read too
        guard textsKnown, m.threadID != 0 else { // no mark: that text only (before the texts are known, as an open)
            readHere.insert(m.id)
            if m.threadID != 0 { readEarly.insert(m.threadID) }
            return
        }
        if marks.read(thread: m.threadID, through: m.id) { save() }
    }

    /// The conversations read before the texts could be counted from, now that they can: each mark rises over the texts
    /// held from it up that are read (here, on the Android phone, or sent), up to the last one before the first text
    /// still unread (one the sync brought later, never shown). The texts read here above that stay read in memory, and
    /// the conversation is folded again at each refresh (when that text is read on the Android phone, say) until no
    /// text read here lies above its mark: then the mark keeps them across a relaunch.
    private func foldEarlyReads(_ messages: some Collection<SCv1_SmsMessage>) {
        guard textsKnown, !readEarly.isEmpty else { return }
        var marked = false
        for t in readEarly.sorted() {
            let from = marks.threads[t] ?? 0
            let above = messages.filter({ $0.threadID == t && $0.id > from }).sorted(by: { $0.id < $1.id })
            var through = from
            for m in above {
                guard m.box != .inbox || m.read || readHere.contains(m.id) else { break } // unread: not shown
                through = m.id
            }
            if through > from, marks.read(thread: t, through: through) { marked = true }
            let pending = above.contains { $0.id > through && readHere.contains($0.id) } // read here, above the mark
            if !pending { readEarly.remove(t) }
        }
        if marked { save() }
    }

    /// Missed call [ref] is counted, not seen yet (`noteMissedCall`): its notice is still news.
    public func isUnseen(_ ref: Data) -> Bool {
        prepare()
        return marks.unseenCalls.contains(ref)
    }

    /// A missed call the gateway reported (`missed_call`), not seen yet; the same `call_ref` counts once.
    public func noteMissedCall(_ ref: Data) {
        prepare()
        guard marks.addUnseenCall(ref) else { return }
        unwritten.insert(ref)
        save()
    }

    /// The gateway's `dataset_changed` of the call log: it comes after a row is written (its content observer), so the
    /// missed calls noted before it are in the Android call log now.
    public func callLogChanged() {
        unwritten = [] // the rows are written
    }

    /// A new session of the gateway is up: the missed calls noted in an earlier one count as written. Android writes the
    /// row as the call ends, and a session takes seconds to come up [I]; their `dataset_changed` may have been lost
    /// with the session that ended (the gateway sends it only to a session).
    public func sessionStarted() {
        unwritten = [] // noted in an earlier session
    }

    /// A cursor sync request of the call log goes out: it reads the rows of the missed calls not seen now whose row is
    /// written (`callLogChanged`; all of them after a relaunch). The cursor pages upward, so its sync reads them all
    /// before its last page, also when this request is not its first.
    public func callLogRequested() {
        prepare()
        requestedCalls.formUnion(marks.unseenCalls.filter { !unwritten.contains($0) })
    }

    /// The call log's cursor sync ended (its last page): the calls it read are in the list from now on. One that ended
    /// without it (a refusal, a lost session) is resumed from its cursor: what it was to read is read then.
    public func callLogSynced() {
        listedCalls.formUnion(requestedCalls)
        requestedCalls = []
    }

    /// The missed calls [lists] show while they are on display, now seen (NF-3 design 6, revisited for owner decision
    /// D38 item 3: a missed call counts as seen once a list that shows it is on screen):
    /// - the call log's list (`MissedCallsList.callLog`: the development Recents, and the shell's Recents while the
    ///   Android phone serves its call log) shows the calls whose call-log row its sync has brought (`callLogSynced`);
    ///   with no call log served it shows none of them, and sees none;
    /// - the shell's list of their own (`MissedCallsList.missedCalls`, shown instead of Recents' rows while no call log
    ///   is served) shows every missed call not seen yet: those the store holds as rows (`ConversationStore.missedCalls`)
    ///   and those an earlier process noted as one line (`ConversationStore.unseenMissedCallsNotHeld`).
    /// Returns the ones seen now.
    @discardableResult
    public func missedCallsSeen(in lists: Set<MissedCallsList> = [.callLog]) -> [Data] {
        prepare()
        let everyOne = lists.contains(.missedCalls)
        let listed = lists.contains(.callLog)
        let seen = marks.unseenCalls.filter { everyOne || (listed && listedCalls.contains($0)) }
        guard !seen.isEmpty else { return [] }
        marks.unseenCalls.removeAll { seen.contains($0) }
        listedCalls.subtract(seen)
        save()
        return seen
    }

    /// The missed calls not seen here, oldest first (their `call_ref`s): the shell's list of their own counts those the
    /// store no longer holds (`ConversationStore.unseenMissedCallsNotHeld`).
    public var unseenCallRefs: [Data] {
        prepare()
        return marks.unseenCalls
    }

    public var unseenMissedCalls: Int { marks.unseenCalls.count }

    /// The counts over [messages] (each gateway id once), without changing anything.
    public func counts(_ messages: some Sequence<SCv1_SmsMessage>) -> BadgeCounts {
        prepare()
        var unread = Set<UInt64>()
        for m in messages where isUnread(m) { unread.insert(m.id) }
        return BadgeCounts(unreadTexts: unread.count, unseenMissedCalls: marks.unseenCalls.count)
    }

    /// The store's texts can now be counted from (the app: its session's SMS cursor sync has ended, `textsCountable`).
    /// Until then, after a launch or `clear`, no badge is set and no mark rises: the held texts are not all back yet,
    /// and iOS keeps the badge it showed. The next `refresh` raises the marks of the conversations read meanwhile.
    public func textsSettled() {
        textsKnown = true
    }

    /// Whether the store's view of the texts is complete enough to count from: a session of the stored pairing with the
    /// Android phone's status, whose SMS cursor sync has really ended ([smsSyncPending] false: its last page came) or is
    /// not served ([smsSyncServed] false). Never at the session's page cap (the newest rows are not held then) nor after
    /// a refusal (the sync is asked again).
    public static func textsCountable(connected: Bool, statusKnown: Bool, smsSyncServed: Bool, smsSyncPending: Bool) -> Bool {
        guard connected, statusKnown else { return false }
        return !smsSyncServed || !smsSyncPending
    }

    /// `textsCountable` from the command client: its session, the Android phone's status and `needsSync`, which keeps
    /// `.sms` until a cursor sync page without `has_more` came (a refusal or the page cap keeps it).
    public static func textsCountable(_ client: CommandClient) -> Bool {
        textsCountable(connected: client.connected, statusKnown: client.deviceStatus != nil,
                       smsSyncServed: client.deviceStatus?.features.contains(.smsSync) == true,
                       smsSyncPending: client.needsSync.contains(.sms))
    }

    /// Follows the screens and the store: the marks of conversations read before the texts were known rise
    /// (`foldEarlyReads`), each conversation in [visible] (its thread on screen and not covered, the app in front) is
    /// read, and the missed calls shown by [missedLists] (the lists on screen and not covered, the app in front) are
    /// seen (`missedCallsSeen(in:)`); then the counts over [messages], the texts read since the last refresh (here, or
    /// by the Android phone's read flag), the missed calls seen, and the badge to set.
    public func refresh(_ messages: some Collection<SCv1_SmsMessage>, visible: Set<String>,
                        missedLists: Set<MissedCallsList>) -> Refresh {
        prepare()
        foldEarlyReads(messages)
        for id in visible.sorted() { read(conversation: id, in: messages) }
        let seen = missedLists.isEmpty ? [] : missedCallsSeen(in: missedLists)
        var unread = Set<UInt64>()
        var read = Set<UInt64>()
        for m in messages where m.box == .inbox {
            if isUnread(m) { unread.insert(m.id) } else if counted.contains(m.id) { read.insert(m.id) }
        }
        counted = unread
        let counts = BadgeCounts(unreadTexts: unread.count, unseenMissedCalls: marks.unseenCalls.count)
        return Refresh(counts: counts, read: read.sorted(), callsSeen: seen, badge: badge(counts))
    }

    /// `refresh` with the call log's list on display ([missedListOpened]) or no missed-calls list.
    public func refresh(_ messages: some Collection<SCv1_SmsMessage>, visible: Set<String>,
                        missedListOpened: Bool) -> Refresh {
        refresh(messages, visible: visible, missedLists: missedListOpened ? [.callLog] : [])
    }

    /// The badge to set for [counts]: only once the marks and the texts are known, and only when it changed since the
    /// last one set (`badgeNotShown` forgets that one).
    private func badge(_ counts: BadgeCounts) -> Int? {
        guard loaded, textsKnown else { return nil }
        let b = counts.badge
        guard b != shown else { return nil }
        shown = b
        return b
    }

    /// The badge last returned was not shown (`setBadgeCount` failed, or badges were not allowed yet): the next refresh
    /// returns it again.
    public func badgeNotShown() {
        shown = nil
    }

    /// Unpair, or a new pairing committed: the marks go (the stored file too) with the pairing, and the badge is 0, set
    /// at once (returned). The next pairing's badge waits until its texts can be counted from.
    @discardableResult
    public func clear() -> Int {
        marks = ReadMarks()
        readHere.removeAll()
        readEarly.removeAll()
        counted.removeAll()
        late.removeAll()
        listedCalls.removeAll()
        requestedCalls.removeAll()
        unwritten.removeAll()
        store.clear()
        loaded = true
        textsKnown = false
        shown = 0
        return 0
    }
}

/// A notice in Notification Center as `ReadNotices` sees it: its identifier and its thread.
public struct DeliveredNotice: Equatable, Sendable {
    public let identifier: String
    public let thread: String

    public init(identifier: String, thread: String) {
        self.identifier = identifier
        self.thread = thread
    }
}

/// Which notices go when something is read. Never a "Not sent" / "Not confirmed" notice or a draft (`sms-reply-…`:
/// the person's own text, NF-2 keeps it until its sheet has it), a call notice, or a test notice.
public enum ReadNotices {
    static let summaryPrefix = "sms-more-"

    /// The notices of received texts [ids] (`sms-<id>`): they go when the texts are read (here or on the Android phone).
    public static func texts(_ ids: some Sequence<UInt64>) -> [String] {
        ids.map { NotificationRoutes.messagePrefix + "\($0)" }
    }

    /// The person opened a conversation's thread: the delivered notices of the texts it holds ([held], all read now)
    /// go, in whatever thread they were posted. Never one of a text not held: whether it is read is not known (the sync
    /// may not have brought it yet, or it is in another of the conversation's Android conversations); the sweep removes
    /// it once it is held and read (`sweep`).
    public static func conversation(_ delivered: [DeliveredNotice], held: Set<UInt64>) -> [String] {
        delivered.compactMap { d in
            guard case (.message, let id)? = NotificationRoutes.kind(ofIdentifier: d.identifier) else { return nil }
            return held.contains(id) ? d.identifier : nil
        }
    }

    /// The missed calls [refs] were seen: exactly their notices go (`PhoneNotice.missedCall`'s identifier), never one
    /// posted for a call not seen yet.
    public static func missedCalls(_ refs: [Data]) -> [String] {
        refs.map { PhoneNotice.missedCall(ref: $0, number: "").identifier }
    }

    /// Once the texts can be counted from (after a launch), and whenever the last unread text was read: the delivered
    /// notices of texts held and read ([isRead]: on the Android phone while this app did not run, or here, also by a
    /// mark after a relaunch), and, when no text is unread ([noneUnread]), the summary of recovered texts.
    public static func sweep(_ delivered: [DeliveredNotice], isRead: (UInt64) -> Bool, noneUnread: Bool) -> [String] {
        delivered.compactMap { d in
            if case (.message, let id)? = NotificationRoutes.kind(ofIdentifier: d.identifier) {
                return isRead(id) ? d.identifier : nil
            }
            return noneUnread && d.identifier.hasPrefix(summaryPrefix) ? d.identifier : nil
        }
    }
}

/// A list that shows missed calls (NF-3; owner decision D38 item 3).
public enum MissedCallsList: Hashable, Sendable, CaseIterable {
    /// The Android phone's call log as Recents lists it: the development `RecentsList`, and the product shell's Recents
    /// while the Android phone serves its call log. It shows the calls whose row its sync brought.
    case callLog
    /// The product shell's list of the missed calls this iPhone learned from call events, shown instead of Recents'
    /// rows while the Android phone serves no call log: every missed call not seen yet is on it.
    case missedCalls
}

/// A screen that reads texts or sees missed calls while it is on display (`ShownScreens`).
public enum ReadScreen: Hashable, Sendable {
    /// Conversation [id]'s thread (`Conversation.id`, `PhoneFormat.matchKey` of the address): in the messages list's
    /// navigation (the development `ThreadView`, the shell's thread) or, [inNoticeSheet], in a tapped notice's sheet
    /// (NF-2).
    case thread(String, inNoticeSheet: Bool)
    /// A list that shows missed calls.
    case missedCalls(MissedCallsList)
}

/// The screens on display, as the read state needs them (`PhoneCenter`), from the development views and the product
/// shell alike (the shell reports through `LiveShellSource`, the same calls with the same counts): the conversations
/// whose thread is shown (in a list's navigation, or in a tapped notice's sheet, NF-2), and the lists that show missed
/// calls (`MissedCallsList`). One counts only while nothing covers it: an open sheet of the development screens
/// (`heldInput`: a composer, the USSD sheet, the call screen, the scanner; the notice's sheet itself covers the list),
/// the call screen, or the SIM choice of a call from the Phone app (the shell reports its own sheets as its screens
/// going, `ShellReadScreens`). A count each, as a screen can appear twice before it disappears (two views of one
/// conversation, or a view of each surface while the root switches).
public struct ShownScreens: Equatable, Sendable {
    private var listThreads: [String: Int] = [:]
    private var sheetThreads: [String: Int] = [:]
    private var lists: [MissedCallsList: Int] = [:]

    public init() {}

    public mutating func appeared(_ screen: ReadScreen) {
        switch screen {
        case .thread(let id, let inNoticeSheet):
            if inNoticeSheet { sheetThreads[id, default: 0] += 1 } else { listThreads[id, default: 0] += 1 }
        case .missedCalls(let list):
            lists[list, default: 0] += 1
        }
    }

    /// One too many (a screen that never appeared) changes nothing.
    public mutating func disappeared(_ screen: ReadScreen) {
        switch screen {
        case .thread(let id, let inNoticeSheet):
            if inNoticeSheet { Self.drop(id, from: &sheetThreads) } else { Self.drop(id, from: &listThreads) }
        case .missedCalls(let list):
            Self.drop(list, from: &lists)
        }
    }

    public mutating func threadAppeared(_ id: String, inNoticeSheet: Bool) {
        appeared(.thread(id, inNoticeSheet: inNoticeSheet))
    }

    public mutating func threadDisappeared(_ id: String, inNoticeSheet: Bool) {
        disappeared(.thread(id, inNoticeSheet: inNoticeSheet))
    }

    /// The call log's list (the development `RecentsList`).
    public mutating func recentsAppeared() { appeared(.missedCalls(.callLog)) }

    public mutating func recentsDisappeared() { disappeared(.missedCalls(.callLog)) }

    private static func drop<K: Hashable>(_ key: K, from counts: inout [K: Int]) {
        guard let n = counts[key] else { return }
        counts[key] = n > 1 ? n - 1 : nil
    }

    /// The threads not covered, with [covering] sheets or dialogs open (the notice's sheet among them while it shows a
    /// thread): the notice sheet's thread when nothing else is open over it, else the list's when nothing is open.
    public func visibleThreads(covering: Int) -> Set<String> {
        if !sheetThreads.isEmpty { return covering <= 1 ? Set(sheetThreads.keys) : [] }
        return covering == 0 ? Set(listThreads.keys) : []
    }

    /// The missed-calls lists on display that nothing covers.
    public func visibleMissedLists(covering: Int) -> Set<MissedCallsList> {
        guard covering == 0, sheetThreads.isEmpty else { return [] }
        return Set(lists.keys)
    }

    /// The call log's list (the development Recents) is on display and nothing covers it.
    public func recentsVisible(covering: Int) -> Bool {
        visibleMissedLists(covering: covering).contains(.callLog)
    }
}

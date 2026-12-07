// NF-3 (docs/product/NATIVE-FEEL.md): read state on the iPhone and the app icon badge. The pure part, host-tested: the
// iPhone's read marks, the badge's arithmetic, which notices go when a thread or the missed-calls list is opened or a
// text is read on the Android phone, and what Unpair clears. The app (`PhoneCenter`, `LocalNotifier`, the thread and
// Recents screens) only applies what these say.
//
// Unread is the conversation store's own notion (`ConversationStore`: a received text the Android phone has not marked
// read), less what was read on this iPhone. Missed calls are the store's `missed_call`s, less those seen here. Nothing
// here holds a number, a text or a name: the marks are the gateway's ids (its Android conversation id `thread_id`, its
// SMS row id, its call reference `call_ref`). Log words are counts only.

import Foundation
import SimCompanionProtocol

/// What this iPhone keeps of its read state across launches (`ReadMarksFile`): gateway ids only.
public struct ReadMarks: Equatable, Sendable {
    /// Android conversations with a mark at most; the ones read longest ago (lowest mark) go first.
    public static let maxThreads = 1_000
    /// Missed calls not seen here, at most (as `ConversationStore` keeps 50); the oldest go first.
    public static let maxUnseenCalls = 50

    /// Per Android conversation (the gateway's `thread_id`): the highest gateway SMS id read on this iPhone. Every text
    /// of that conversation up to it is read here (as the Android phone's own mark read of a thread up to an id).
    public var threads: [UInt64: UInt64]
    /// Missed calls not seen on this iPhone yet (their `call_ref`, a random id of the gateway), oldest first.
    public var unseenCalls: [Data]

    public init(threads: [UInt64: UInt64] = [:], unseenCalls: [Data] = []) {
        self.threads = threads
        self.unseenCalls = unseenCalls
    }

    public var isEmpty: Bool { threads.isEmpty && unseenCalls.isEmpty }

    /// [m] is covered by its conversation's mark (a text without an Android conversation id never is).
    public func covers(_ m: SCv1_SmsMessage) -> Bool {
        guard m.threadID != 0, let through = threads[m.threadID] else { return false }
        return m.id <= through
    }

    /// Raises conversation [thread]'s mark to [id] (never lowers it). Returns whether it changed.
    @discardableResult
    public mutating func read(thread: UInt64, through id: UInt64) -> Bool {
        guard thread != 0, id > (threads[thread] ?? 0) else { return false }
        threads[thread] = id
        if threads.count > Self.maxThreads {
            let drop = threads.sorted { $0.value != $1.value ? $0.value < $1.value : $0.key < $1.key }
                .prefix(threads.count - Self.maxThreads).map(\.key)
            for k in drop { threads[k] = nil }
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

    /// The stored marks with what this process added before they could be read: the higher mark per conversation, the
    /// missed calls of both (each once, the stored ones first), within the bounds.
    func merged(with added: ReadMarks) -> ReadMarks {
        var m = self
        for (t, through) in added.threads.sorted(by: { $0.key < $1.key }) { m.read(thread: t, through: through) }
        for ref in added.unseenCalls { m.addUnseenCall(ref) }
        return m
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
        for e in s.threads where e.t != 0 && e.to != 0 { marks.threads[e.t] = max(marks.threads[e.t] ?? 0, e.to) }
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
                            threads: marks.threads.sorted { $0.key < $1.key }.map { Stored.Thread(t: $0.key, to: $0.value) },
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
        /// Missed calls seen now (the missed-calls list opened).
        public let callsSeen: Int
        /// The app icon badge to set now; nil: leave it (not countable yet, or unchanged since the last one set).
        public let badge: Int?

        public init(counts: BadgeCounts, read: [UInt64], callsSeen: Int, badge: Int?) {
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
    /// Received texts without an Android conversation id (`thread_id` 0) read here: memory only.
    private var readRows: Set<UInt64> = []
    /// Received texts counted unread at the last `refresh` (memory only).
    private var counted: Set<UInt64> = []
    /// Received texts new to this iPhone whose id a mark of this iPhone already covered (`arrived`): unread until their
    /// conversation is read again. Memory only.
    private var late: Set<UInt64> = []
    /// The texts' history was reset (`textsReset`) before the stored marks could be read: theirs go when they are.
    private var storedTextsGone = false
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
            // A history reset meanwhile (`textsReset`): the stored texts' marks are another history's.
            let kept = storedTextsGone ? ReadMarks(unseenCalls: stored.unseenCalls) : stored
            let all = kept.merged(with: marks)
            marks = all
            if all != stored { store.save(all) }
        }
    }

    private func save() {
        guard loaded else { return } // a file that cannot be read now is never replaced
        if marks.isEmpty { store.clear() } else { store.save(marks) }
    }

    /// Read on this iPhone: its conversation's mark covers it (and it did not come in late), or (no conversation id) it
    /// was read in this process.
    public func isReadHere(_ m: SCv1_SmsMessage) -> Bool {
        (marks.covers(m) && !late.contains(m.id)) || (m.threadID == 0 && readRows.contains(m.id))
    }

    /// A received text new to this iPhone (the store notices it now: never held or notified here before). A mark that
    /// covers it was set without it (its event was lost and it came back late, below a text read here): it stays unread
    /// until its conversation is read again. Memory only: after a relaunch the mark covers it again.
    public func arrived(_ m: SCv1_SmsMessage) {
        prepare()
        if m.box == .inbox, marks.covers(m) { late.insert(m.id) }
    }

    /// Counted unread: received, not marked read on the Android phone, not read here. Call `prepare()` first.
    public func isUnread(_ m: SCv1_SmsMessage) -> Bool {
        m.box == .inbox && !m.read && !isReadHere(m)
    }

    /// The person opened conversation [id] (`Conversation.id`), or it is on screen with the app in front: every text
    /// of it in [messages] is read here, by its Android conversation, up to the highest gateway id held there; a later
    /// text of the conversation (a higher id) is unread again. Returns whether a mark changed.
    @discardableResult
    public func read(conversation id: String, in messages: some Sequence<SCv1_SmsMessage>) -> Bool {
        prepare()
        var highest: [UInt64: UInt64] = [:]
        var changed = false
        for m in messages where PhoneFormat.matchKey(m.address) == id {
            if m.threadID == 0 {
                if m.box == .inbox, !m.read, readRows.insert(m.id).inserted { changed = true }
            } else {
                highest[m.threadID] = max(highest[m.threadID] ?? 0, m.id)
                if late.remove(m.id) != nil { changed = true }
            }
        }
        var marked = false
        for (t, through) in highest.sorted(by: { $0.key < $1.key }) where marks.read(thread: t, through: through) {
            marked = true
        }
        if marked { save() }
        return changed || marked
    }

    /// The gateway cannot resume the SMS sync (`CURSOR_INVALID`: unknown, expired, history deleted, store reset): its ids
    /// may now be another history's, so the texts' marks go, as the SMS notice mark does. The unseen missed calls stay.
    /// Texts read here before then may count unread again: the safe side (never a new text counted read).
    public func textsReset() {
        if !loaded { storedTextsGone = true }
        marks.threads.removeAll()
        readRows.removeAll()
        late.removeAll()
        save()
    }

    /// A missed call the gateway reported (`missed_call`), not seen yet; the same `call_ref` counts once.
    public func noteMissedCall(_ ref: Data) {
        prepare()
        if marks.addUnseenCall(ref) { save() }
    }

    /// The missed-calls list was opened: every missed call is seen. Returns how many were not seen before.
    @discardableResult
    public func missedCallsSeen() -> Int {
        prepare()
        let n = marks.unseenCalls.count
        guard n > 0 else { return 0 }
        marks.unseenCalls.removeAll()
        save()
        return n
    }

    public var unseenMissedCalls: Int { marks.unseenCalls.count }

    /// The counts over [messages] (each gateway id once), without changing anything.
    public func counts(_ messages: some Sequence<SCv1_SmsMessage>) -> BadgeCounts {
        prepare()
        var unread = Set<UInt64>()
        for m in messages where isUnread(m) { unread.insert(m.id) }
        return BadgeCounts(unreadTexts: unread.count, unseenMissedCalls: marks.unseenCalls.count)
    }

    /// The store's texts can now be counted from (the app: its session's SMS sync has ended, see `textsCountable`).
    /// Until then, after a launch or `clear`, no badge is set: the held texts are not all back yet, and iOS keeps the
    /// badge it showed.
    public func textsSettled() {
        textsKnown = true
    }

    /// Whether the store's view of the texts is complete enough to count from: a session of the stored pairing with the
    /// Android phone's status, whose SMS cursor sync has no page left ([smsSyncPending] false), has reached its session
    /// cap ([smsSyncCapped]), or is not served ([smsSyncServed] false).
    public static func textsCountable(connected: Bool, statusKnown: Bool, smsSyncServed: Bool, smsSyncPending: Bool,
                                      smsSyncCapped: Bool) -> Bool {
        guard connected, statusKnown else { return false }
        return !smsSyncServed || !smsSyncPending || smsSyncCapped
    }

    /// Follows the screens and the store: each conversation in [visible] (its thread on screen, the app in front) is
    /// read, and the missed calls are seen when [missedListOpened] (the list appeared, or the app came to the front with
    /// it on screen; a missed call reported while it stays on screen counts until it is opened again); then the counts over [messages], the texts read since
    /// the last refresh (here, or by the Android phone's read flag), and the badge to set.
    public func refresh(_ messages: some Collection<SCv1_SmsMessage>, visible: Set<String>,
                        missedListOpened: Bool) -> Refresh {
        prepare()
        for id in visible.sorted() { read(conversation: id, in: messages) }
        let seen = missedListOpened ? missedCallsSeen() : 0
        var unread = Set<UInt64>()
        var read = Set<UInt64>()
        for m in messages where m.box == .inbox {
            if isUnread(m) { unread.insert(m.id) } else if counted.contains(m.id) { read.insert(m.id) }
        }
        counted = unread
        let counts = BadgeCounts(unreadTexts: unread.count, unseenMissedCalls: marks.unseenCalls.count)
        return Refresh(counts: counts, read: read.sorted(), callsSeen: seen, badge: badge(counts))
    }

    /// The badge to set for [counts]: only once the marks and the texts are known, and only when it changed.
    private func badge(_ counts: BadgeCounts) -> Int? {
        guard loaded, textsKnown else { return nil }
        let b = counts.badge
        guard b != shown else { return nil }
        shown = b
        return b
    }

    /// Unpair, or a new pairing committed: the marks go (the stored file too) with the pairing, and the badge is 0, set
    /// at once (returned). The next pairing's badge waits until its texts can be counted from.
    @discardableResult
    public func clear() -> Int {
        marks = ReadMarks()
        readRows.removeAll()
        counted.removeAll()
        late.removeAll()
        store.clear()
        loaded = true
        storedTextsGone = false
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
    static let missedPrefix = "missed-"
    static let summaryPrefix = "sms-more-"

    /// The notices of received texts [ids] (`sms-<id>`): they go when the texts are read (here or on the Android phone).
    public static func texts(_ ids: some Sequence<UInt64>) -> [String] {
        ids.map { NotificationRoutes.messagePrefix + "\($0)" }
    }

    /// The person opened a conversation's thread: its delivered text notices go. Those in its notification thread
    /// (`sms-c-` and its [token], NF-2), also of texts not held now (iOS ended the app since), and those of the texts it
    /// holds ([held]), also when posted in the shared thread (no key then).
    public static func conversation(_ delivered: [DeliveredNotice], token: String?, held: Set<UInt64>) -> [String] {
        let thread = token.map { NotificationRoutes.threadIdentifier($0) }.flatMap { $0 == NotificationRoutes.sharedThread ? nil : $0 }
        return delivered.compactMap { d in
            guard case (.message, let id)? = NotificationRoutes.kind(ofIdentifier: d.identifier) else { return nil }
            return d.thread == thread || held.contains(id) ? d.identifier : nil
        }
    }

    /// The missed-calls list was opened: every delivered missed-call notice goes.
    public static func missedCalls(_ delivered: [DeliveredNotice]) -> [String] {
        delivered.map(\.identifier).filter { $0.hasPrefix(missedPrefix) }
    }

    /// Once the texts can be counted from (after a launch), and whenever the last unread text was read: the delivered
    /// notices of texts held and read ([isRead]: on the Android phone while this app did not run, or here), and, when
    /// no text is unread ([noneUnread]), the summary of recovered texts.
    public static func sweep(_ delivered: [DeliveredNotice], isRead: (UInt64) -> Bool, noneUnread: Bool) -> [String] {
        delivered.compactMap { d in
            if case (.message, let id)? = NotificationRoutes.kind(ofIdentifier: d.identifier) {
                return isRead(id) ? d.identifier : nil
            }
            return noneUnread && d.identifier.hasPrefix(summaryPrefix) ? d.identifier : nil
        }
    }
}

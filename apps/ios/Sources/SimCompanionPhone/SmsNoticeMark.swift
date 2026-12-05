// The one piece of message state the iPhone keeps across app launches (WS-I): how far the SMS sync of the current
// pairing has reached, as a gateway row id, the iPhone's clock when the pairing's first full sync began (its first
// page), and the ids notified from `sms_event` above that row. It lets the sync after a reconnect or a relaunch tell
// messages that arrived while the iPhone was not told from history the iPhone already had, so they are notified once
// (MESSAGES.md §5.3, companion behaviour). Gateway ids, times and a count only: never a number, a text or a name; never logged.

import Foundation

public struct SmsNoticeMark: Equatable, Sendable {
    /// Ids remembered in `notified` at most (oldest dropped first).
    public static let maxNotified = 256

    /// A message notified from its `sms_event`: its gateway id and its gateway timestamp. The timestamp tells it from a
    /// later message that reuses the id (the Android SMS table can reuse the id of a deleted newest row).
    public struct Notified: Equatable, Sendable {
        public let id: UInt64
        public let timestampMs: UInt64

        public init(id: UInt64, timestampMs: UInt64) {
            self.id = id
            self.timestampMs = timestampMs
        }
    }

    /// The highest gateway id the SMS sync of this pairing has delivered or found to be history (pages come in id
    /// order). Set by the first page of the pairing's first full sync (0 for an empty page) and raised by later pages and
    /// by the gap fetch's search for the floor. It can be below history the iPhone never received (the windowed first
    /// page holds the oldest rows of the window, or none); the floor keeps that history silent. Nil: no first page yet.
    public var syncedThrough: UInt64?
    /// This iPhone's wall clock (ms since 1970) when that first page arrived: every row the gateway held then is history,
    /// so a page message whose timestamp is older is never notified, whatever its id. Set once per mark; pulled back to
    /// the clock if the clock is later seen behind it (it was set while the clock was ahead), but only when the gap
    /// fetch has just put the mark at the gateway's newest row (never while the mark may be below history). 0 with no mark.
    public var floorMs: UInt64
    /// Messages above `syncedThrough` already notified (from `sms_event`), oldest first, so a later page or a
    /// relaunch's sync does not notify them again.
    public var notified: [Notified]

    public init(syncedThrough: UInt64? = nil, floorMs: UInt64 = 0, notified: [Notified] = []) {
        self.syncedThrough = syncedThrough
        self.floorMs = floorMs
        self.notified = notified
    }

    public var isEmpty: Bool { syncedThrough == nil && notified.isEmpty }

    func wasNotified(_ id: UInt64, timestampMs: UInt64) -> Bool {
        notified.contains { $0.id == id && $0.timestampMs == timestampMs }
    }
}

/// Where the mark is kept. The app keeps it in a file (`SmsNoticeMarkFile`); tests use memory.
public protocol SmsNoticeMarkStore: AnyObject {
    /// The stored mark; nil when there is none or it cannot be read (then the next sync is a first full sync: silent).
    func load() -> SmsNoticeMark?
    func save(_ mark: SmsNoticeMark)
    func clear()
}

public final class MemorySmsNoticeMarkStore: SmsNoticeMarkStore {
    public private(set) var mark: SmsNoticeMark?
    public private(set) var saves = 0
    public private(set) var clears = 0

    public init(_ mark: SmsNoticeMark? = nil) { self.mark = mark }

    public func load() -> SmsNoticeMark? { mark }

    public func save(_ mark: SmsNoticeMark) {
        self.mark = mark
        saves += 1
    }

    public func clear() {
        mark = nil
        clears += 1
    }
}

/// The mark in a small file of the app's own container, next to the install id file (`InstallIdFile`, same rules):
/// excluded from backups and readable after the first unlock (a background relaunch while locked can read it; nothing
/// runs before the first unlock: ADR-0009 decision 7). A delete and reinstall removes the container and a restore never
/// brings the file back, so a new install starts with a first full sync; the app deletes it on unpair and when a new
/// pairing is committed (`ConversationStore.clear()`).
public final class SmsNoticeMarkFile: SmsNoticeMarkStore {
    public static let name = "sc-sms-notice-mark-v1"
    static let version = 1

    private let directory: () -> URL?

    /// [directory]: where the file lives, asked at each use, so nothing is touched before the store first needs the
    /// mark (Application Support in the app).
    public init(locating directory: @escaping () -> URL?) {
        self.directory = directory
    }

    /// A fixed directory (tests); nil: no file, so no mark.
    public convenience init(directory: URL?) {
        self.init(locating: { directory })
    }

    /// The app's file: Application Support, like the install id.
    public static func applicationSupport() -> SmsNoticeMarkFile {
        SmsNoticeMarkFile(locating: {
            try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil,
                                         create: true)
        })
    }

    public var url: URL? { directory()?.appendingPathComponent(Self.name, isDirectory: false) }

    private struct Stored: Codable {
        struct Entry: Codable {
            var id: UInt64
            var ts: UInt64
        }
        var v: Int
        var through: UInt64?
        var floor: UInt64
        var notified: [Entry]
    }

    public func load() -> SmsNoticeMark? {
        guard let url, let data = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(Stored.self, from: data),
              s.v == Self.version, s.notified.count <= SmsNoticeMark.maxNotified else { return nil }
        return SmsNoticeMark(syncedThrough: s.through, floorMs: s.floor,
                             notified: s.notified.map { SmsNoticeMark.Notified(id: $0.id, timestampMs: $0.ts) })
    }

    public func save(_ mark: SmsNoticeMark) {
        let stored = Stored(v: Self.version, through: mark.syncedThrough, floor: mark.floorMs,
                            notified: mark.notified.map { Stored.Entry(id: $0.id, ts: $0.timestampMs) })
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
            // Never keep a file that may not be excluded from backups; without it the next sync is a first full sync.
            try? FileManager.default.removeItem(at: url)
        }
    }

    public func clear() {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

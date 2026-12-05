// The one piece of message state the iPhone keeps across app launches (WS-I): how far the SMS cursor sync of the
// current pairing has reached, as a gateway row id, plus the ids notified from `sms_event` above it. It lets the sync
// after a relaunch tell messages that arrived while the app was not running from history the iPhone already had, so
// they are notified once (MESSAGES.md §5.3, companion behaviour). Gateway ids and a count only: never a number, a
// text, a name or a time; never logged.

import Foundation

public struct SmsNoticeMark: Equatable, Sendable {
    /// Ids remembered in `notified` at most (oldest dropped first).
    public static let maxNotified = 256

    /// The highest gateway id an SMS cursor sync of this pairing has delivered, once a first full sync ran to its end
    /// (pages come in id order, so everything at or below it was delivered). Nil: no first full sync has ended yet.
    public var syncedThrough: UInt64?
    /// Ids above `syncedThrough` already notified (from `sms_event`), oldest first, so a later page or a relaunch's
    /// sync does not notify them again.
    public var notified: [UInt64]

    public init(syncedThrough: UInt64? = nil, notified: [UInt64] = []) {
        self.syncedThrough = syncedThrough
        self.notified = notified
    }

    public var isEmpty: Bool { syncedThrough == nil && notified.isEmpty }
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
        var v: Int
        var through: UInt64?
        var notified: [UInt64]
    }

    public func load() -> SmsNoticeMark? {
        guard let url, let data = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(Stored.self, from: data),
              s.v == Self.version, s.notified.count <= SmsNoticeMark.maxNotified else { return nil }
        return SmsNoticeMark(syncedThrough: s.through, notified: s.notified)
    }

    public func save(_ mark: SmsNoticeMark) {
        guard let url, let data = try? JSONEncoder().encode(Stored(v: Self.version, through: mark.syncedThrough,
                                                                   notified: mark.notified)) else { return }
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

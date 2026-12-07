// NF-2: the key of the conversation tokens (`ConversationTokens`) that group a conversation's notifications and route a
// tap or a reply back to it. 32 random bytes; no number, text or name. Kept across launches, so a notice posted by an
// earlier process (iOS ended the app for memory) still finds its conversation.

import Foundation

/// The key in a small file of the app's own container, next to the SMS notice mark (`SmsNoticeMarkFile`, same rules):
/// excluded from backups and readable after the first unlock. A delete and reinstall removes it; the app deletes it on
/// unpair and when a new pairing is committed (`PhoneCenter.clear()`), after removing the notices that used it. Without
/// it no token can be made or matched: notices then use the shared thread, offer no Reply, and a tap opens the app only.
public final class NoticeKeyFile {
    public static let name = "sc-notice-key-v1"
    public static let keyBytes = 32

    private let directory: () -> URL?

    /// [directory]: where the file lives, asked at each use (Application Support in the app).
    public init(locating directory: @escaping () -> URL?) {
        self.directory = directory
    }

    /// A fixed directory (tests); nil: no file, so no key.
    public convenience init(directory: URL?) {
        self.init(locating: { directory })
    }

    /// The app's file: Application Support, like the SMS notice mark.
    public static func applicationSupport() -> NoticeKeyFile {
        NoticeKeyFile(locating: {
            try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil,
                                         create: true)
        })
    }

    public var url: URL? { directory()?.appendingPathComponent(Self.name, isDirectory: false) }

    /// The stored key; nil when there is none, it cannot be read now, or it is not `keyBytes` long.
    public func load() -> Data? {
        guard let url, let data = try? Data(contentsOf: url), data.count == Self.keyBytes else { return nil }
        return data
    }

    /// The stored key, else a new one from [random], written first. Nil when a file exists but cannot be read (before
    /// the first unlock: never replaced then, or the earlier notices would lose their conversation), when [random] gives
    /// the wrong length, or when the new key cannot be written with its protection and backup exclusion. A file of the
    /// wrong length (damaged) is replaced.
    public func loadOrCreate(random: (Int) -> Data) -> Data? {
        guard let url else { return nil }
        do {
            let data = try Data(contentsOf: url)
            if data.count == Self.keyBytes { return data }
        } catch {
            if FileManager.default.fileExists(atPath: url.path) { return nil } // there, not readable now
        }
        let key = random(Self.keyBytes)
        guard key.count == Self.keyBytes else { return nil }
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        do {
            try key.write(to: url, options: options)
            #if canImport(Darwin)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true // set again after each write: an atomic write makes a new file
            var target = url
            try target.setResourceValues(values)
            #endif
            return key
        } catch {
            // Never keep a key that may be in a backup; without it no token is made.
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }

    /// Unpair or a new pairing: the key goes; the next notice makes a new one.
    public func clear() {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

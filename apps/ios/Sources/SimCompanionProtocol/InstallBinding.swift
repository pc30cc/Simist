// Install binding of the companion's stored trust (PAIRING.md section 8; DECISIONS D15). iOS keeps Keychain items when
// an app is deleted, and may bring them back with a restore of an encrypted backup on the same phone; the app must not
// rely on either. So the app keeps a random install id in a file of its own container that is excluded from backups:
// the file is gone after a delete and reinstall, after a restore of the app's data and on another phone. The Keychain
// item carries the install id it was written under (a non-secret attribute), and the app uses a stored record only when
// the two match; otherwise it deletes the record and the user pairs again. This file holds the decision only (host
// tested); the app reads the file and the Keychain and acts on it (CompanionPairing.swift).

import Foundation

/// The install id file, as the app found it.
public enum InstallIdState: Equatable, Sendable {
    case absent
    case present([UInt8])
    /// The file is there but cannot be read now (for example before the first unlock): decide nothing.
    case unreadable
}

/// The Keychain item, as the app found it: only the install id it is bound to, never the record.
public enum StoredRecordState: Equatable, Sendable {
    case absent
    /// `boundTo` is nil for a record written before the binding existed.
    case present(boundTo: [UInt8]?)
    /// The Keychain did not answer (for example before the first unlock): decide nothing.
    case unavailable
}

public enum InstallBindingDecision: Equatable, Sendable {
    public enum Reason: String, Sendable {
        case newInstall = "no install id (a new install, restored app data or another phone)"
        case otherInstall = "it belongs to another install"
        case unbound = "it carries no install binding"
    }

    /// The stored record belongs to this install: use it.
    case keep
    /// An install id and no stored record: nothing to change.
    case nothingStored
    /// Delete the stored record, if there is one; with `newInstallId`, also write a new install id.
    case clear(Reason, newInstallId: Bool)
    /// The file or the Keychain cannot be read now: change nothing and report the trust as unavailable.
    case wait
}

public enum InstallBinding {
    public static let idBytes = 16

    public static func decide(_ id: InstallIdState, _ record: StoredRecordState) -> InstallBindingDecision {
        switch (id, record) {
        case (.unreadable, _), (_, .unavailable):
            return .wait
        case (.absent, _):
            return .clear(.newInstall, newInstallId: true)
        case (.present(let mine), _) where mine.count != idBytes:
            return .clear(.newInstall, newInstallId: true) // a damaged id file: treat it as a new install
        case (.present, .absent):
            return .nothingStored
        case (.present(let mine), .present(let bound)):
            guard let bound else { return .clear(.unbound, newInstallId: false) }
            return equal(bound, mine) ? .keep : .clear(.otherInstall, newInstallId: false)
        }
    }

    /// Length-independent comparison without an early exit.
    static func equal(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in a.indices { diff |= a[i] ^ b[i] }
        return diff == 0
    }
}

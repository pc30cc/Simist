import Foundation
import Observation
import Security
import SimCompanionProtocol
import SimCompanionSecure

/// The companion's stored trust (PAIRING.md section 8; ADR-0007 decision 9, PROPOSED): one generic-password Keychain
/// item, accessible after the first unlock, on this device only (never in backups or on another phone). Keychain items
/// outlive the app, so the first launch after an install clears it (`clearIfFreshInstall`): a reinstalled app pairs
/// again. Never logs the record.
struct KeychainTrustStore {
    enum Loaded {
        case absent
        case ok(TrustRecord)
        /// Present but not a companion record of version 1: cleared, the user pairs again (REPAIR_REQUIRED).
        case unreadable(String)
        /// The Keychain did not answer (for example before the first unlock): try again later, change nothing.
        case unavailable(OSStatus)
    }

    static let service = "com.example.simcompanion.companion.trust"
    static let account = "trust-v1"
    static let installMarker = "sc_trust_install_marker_v1"

    private var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
         kSecAttrAccount as String: Self.account]
    }

    func load() -> Loaded {
        var q = base
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        switch status {
        case errSecSuccess:
            guard let data = out as? Data else { return .unreadable("stored trust is not data") }
            var bytes = [UInt8](data)
            defer { for i in bytes.indices { bytes[i] = 0 } }
            guard let r = TrustRecord.decode(bytes) else { return .unreadable("stored trust does not decode") }
            guard r.role == .companion else { return .unreadable("stored trust is for the other role") }
            return .ok(r)
        case errSecItemNotFound:
            return .absent
        default:
            return .unavailable(status)
        }
    }

    @discardableResult
    func save(_ record: TrustRecord) -> OSStatus {
        var bytes = record.encode()
        defer { for i in bytes.indices { bytes[i] = 0 } }
        let attributes: [String: Any] = [kSecValueData as String: Data(bytes),
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(base as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(base.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        return status
    }

    @discardableResult
    func clear() -> OSStatus { SecItemDelete(base as CFDictionary) }

    /// After the fresh-install check: is a trust item there (readable or not)?
    static func hasStoredTrust() -> Bool {
        let s = KeychainTrustStore()
        _ = s.clearIfFreshInstall()
        if case .absent = s.load() { return false }
        return true
    }

    /// App data (UserDefaults) goes with the app; Keychain items do not. No marker means a fresh install: clear.
    func clearIfFreshInstall(_ defaults: UserDefaults = .standard) -> Bool {
        guard !defaults.bool(forKey: Self.installMarker) else { return false }
        clear()
        defaults.set(true, forKey: Self.installMarker)
        return true
    }
}

/// The companion's pairing (ADR-0007, PROPOSED; spec §11), mirroring GatewayPairing.kt: its static key and the paired
/// gateway's key in the Keychain, the `PairingFlow` states, the `PairingAttempt` a scan fills, and the
/// `CompanionNoiseKeyring` the LK1 session authenticates with. A PAIRING's pin is stored only when the user confirms
/// that both phones show the same code. Logs states and the code only: never key material or the QR text.
@MainActor
@Observable
final class CompanionPairing {
    private(set) var state: PairingState
    private(set) var code: String?
    /// When the scanned payload or the code check runs out (for the countdown).
    private(set) var deadline: Date?
    private(set) var lastProblem: String?

    /// Debug builds only: confirm the code without a tap (unattended device runs); logged when used.
    @ObservationIgnored var autoConfirm = false
    /// Closes the current link session (the session model stops the driver).
    @ObservationIgnored var closeSession: () -> Void = {}

    @ObservationIgnored let keyring: CompanionNoiseKeyring
    @ObservationIgnored private let flow: PairingFlow
    @ObservationIgnored private var record: TrustRecord
    @ObservationIgnored private let store: KeychainTrustStore
    @ObservationIgnored private let log: (String) -> Void
    @ObservationIgnored private var timeout: Task<Void, Never>?

    /// Nil when the Keychain does not answer or no key can be made (the error is logged).
    init?(log: @escaping (String) -> Void) {
        let store = KeychainTrustStore()
        self.store = store
        self.log = log
        if store.clearIfFreshInstall() { log("pairing: first launch after install, stored trust cleared") }
        var initial = PairingState.unpaired
        let loaded: TrustRecord?
        switch store.load() {
        case .ok(let r):
            loaded = r
            if r.peerPublic != nil { initial = .paired }
        case .absent:
            loaded = Self.newRecord(store, log, "no stored trust: new companion key")
        case .unreadable(let why):
            store.clear()
            initial = .repairRequired
            loaded = Self.newRecord(store, log, "stored trust unreadable (\(why)): cleared, new companion key, pairing required")
        case .unavailable(let status):
            log("pairing: Keychain unavailable (status \(status)); try again after unlocking")
            return nil
        }
        guard let record = loaded else { return nil }
        self.record = record
        flow = PairingFlow(initial)
        state = initial
        let monotonicMs = { Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000) }
        keyring = CompanionNoiseKeyring(localPrivate: Data(record.localPrivate), attempt: PairingAttempt(now: monotonicMs),
                                        pinnedPeer: record.peerPublic.map { Data($0) })
        log("pairing state \(initial.rawValue); trust in the Keychain (this device only, after first unlock)")
    }

    private static func newRecord(_ store: KeychainTrustStore, _ log: (String) -> Void, _ why: String) -> TrustRecord? {
        guard let kp = try? generateStaticKeypair(),
              let r = TrustRecord(role: .companion, localPrivate: [UInt8](kp.privateKey), localPublic: [UInt8](kp.publicKey)) else {
            log("pairing: could not make a companion key")
            return nil
        }
        let status = store.save(r)
        log("pairing: \(why)" + (status == errSecSuccess ? "" : " (Keychain save status \(status))"))
        return r
    }

    /// The keyring is worth a session: paired, or a scanned payload waiting for its PAIRING.
    var canAuthenticate: Bool {
        state == .paired || state == .pendingLocalConsent || state == .verifyingPeer
    }

    /// A QR was scanned (camera or the debug launch argument): hold its payload and start the attempt.
    @discardableResult
    func scanned(_ text: String) -> Bool {
        guard flow.state != .paired else {
            problem("already paired: unpair first")
            return false
        }
        if flow.state == .pendingLocalConsent || flow.state == .verifyingPeer { apply(.cancel) }
        if let r = keyring.attempt.scan(text).rejection {
            problem("pairing QR rejected: \(r.rawValue)")
            return false
        }
        lastProblem = nil
        guard apply(.begin) != nil else { return false }
        arm(.milliseconds(PairingConstants.windowMs)) { [weak self] in
            guard let self, self.flow.state == .pendingLocalConsent else { return }
            self.apply(.attemptExpired)
        }
        return true
    }

    func cancel() { apply(.cancel) }
    func confirmCode() { apply(.userConfirmed) }
    func rejectCode() { apply(.userRejected) }
    func unpair() { apply(.unpair) }

    /// The LK1 session of a PAIRING reached READY (key confirmation done on both sides).
    func keyConfirmed(_ code: String) {
        guard apply(.keyConfirmed(code: code)) != nil else { return }
        arm(.milliseconds(PairingConstants.windowMs)) { [weak self] in
            guard let self, self.flow.state == .verifyingPeer else { return }
            self.apply(.attemptExpired)
        }
        if autoConfirm {
            log("pairing code confirmed automatically (debug argument -sc_pairing_autoconfirm)")
            apply(.userConfirmed)
        }
    }

    private func arm(_ after: Duration, _ f: @escaping @MainActor () -> Void) {
        timeout?.cancel()
        deadline = Date().addingTimeInterval(Double(after.components.seconds) + Double(after.components.attoseconds) / 1e18)
        timeout = Task { @MainActor in
            try? await Task.sleep(for: after)
            if !Task.isCancelled { f() }
        }
    }

    private func problem(_ s: String) {
        lastProblem = s
        log("pairing: \(s)")
    }

    @discardableResult
    private func apply(_ e: PairingEvent) -> PairingFlow.Transition? {
        guard let t = flow.on(e) else {
            log("pairing: \(e) ignored in \(flow.state.rawValue)")
            return nil
        }
        for a in t.actions {
            switch a {
            case .eraseAttempt:
                keyring.attempt.cancel()
            case .forgetPeer:
                keyring.unpair()
                if record.peerPublic != nil, let r = record.withPeer(nil) {
                    record = r
                    store.save(r)
                }
            case .closeSession:
                closeSession()
            case .persistPeer:
                if let peer = keyring.pinnedPeerKey, let r = record.withPeer([UInt8](peer)) {
                    record = r
                    let status = store.save(r)
                    if status != errSecSuccess { log("pairing: Keychain save status \(status)") }
                } else {
                    log("pairing: no pinned gateway to store")
                }
            case .clearTrust:
                store.clear()
            }
        }
        // A pin from a PAIRING the user did not confirm never outlives the attempt (the keyring pins at confirmation).
        let attemptOver = t.to != .pendingLocalConsent && t.to != .verifyingPeer && t.to != .paired
        if attemptOver && record.peerPublic == nil && keyring.pinned {
            keyring.unpair()
            closeSession()
        }
        if t.to != .pendingLocalConsent && t.to != .verifyingPeer {
            timeout?.cancel()
            timeout = nil
            deadline = nil
        }
        state = t.to
        code = t.to == .verifyingPeer ? flow.code : nil
        log("pairing \(t.from.rawValue) -> \(t.to.rawValue)" + (t.actions.isEmpty ? "" : " (\(t.actions.map(\.rawValue).joined(separator: ", ")))"))
        return t
    }
}

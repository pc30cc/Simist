import Foundation
import Observation
import Security
import SimCompanionProtocol
import SimCompanionSecure

/// The companion's stored trust (PAIRING.md section 8; ADR-0007 decision 9): one generic-password Keychain item,
/// accessible after the first unlock, on this device only. The item carries, as its non-secret `kSecAttrGeneric`
/// attribute, the install id it was written under (`InstallIdFile`); the app uses it only for that install
/// (`InstallCheck`), so whether iOS keeps a Keychain item after the app is deleted, or brings it back with a restore,
/// does not matter. Never logs the record.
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
    /// The UserDefaults marker of builds up to 522d534 (backed up with the app's data, so not a binding): removed.
    static let legacyInstallMarker = "sc_trust_install_marker_v1"

    /// The install id each save binds the record to; nil only for a store that reads or deletes.
    let installId: [UInt8]?

    private var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
         kSecAttrAccount as String: Self.account]
    }

    /// Whether an item is there and which install id it is bound to: attributes only, never the record.
    func peek() -> (StoredRecordState, OSStatus) {
        var q = base
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        switch status {
        case errSecSuccess:
            let bound = ((out as? [String: Any])?[kSecAttrGeneric as String] as? Data).map { [UInt8]($0) }
            return (.present(boundTo: bound), status)
        case errSecItemNotFound:
            return (.absent, status)
        default:
            return (.unavailable, status)
        }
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

    /// Saves the record bound to `installId`; refuses (errSecParam) without one, so no unbound record is written.
    @discardableResult
    func save(_ record: TrustRecord) -> OSStatus {
        guard let installId, installId.count == InstallBinding.idBytes else { return errSecParam }
        var bytes = record.encode()
        var value = Data(bytes)
        for i in bytes.indices { bytes[i] = 0 }
        defer { value.resetBytes(in: 0..<value.count) } // best effort: Security may have copied it
        return Self.write(base, [kSecValueData as String: value, kSecAttrGeneric as String: Data(installId),
                                 kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly])
    }

    /// Update or add; the dictionaries (and their references to the record's bytes) end with this call.
    private static func write(_ base: [String: Any], _ attributes: [String: Any]) -> OSStatus {
        var status = SecItemUpdate(base as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(base.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        return status
    }

    /// The stored private key for one handshake (DECISIONS D19 item 4; mirrors TrustStore.localPrivateKey in
    /// TrustRecord.kt): a new copy the caller zeroes after use, or nil when no readable companion record with the public
    /// key `expectedPublic` is stored or the Keychain does not answer. The loaded record is erased before this returns.
    func localPrivateKey(expectedPublic: [UInt8]) -> Data? {
        guard case .ok(let r) = load() else { return nil }
        defer { r.erase() }
        guard r.localPublic == expectedPublic else { return nil }
        return Data(r.localPrivate)
    }

    /// Stores `peer` as the pinned gateway (nil: forgets it) in the stored record with the public key `expectedPublic`,
    /// reading the private key only for this call (D19 item 4). errSecItemNotFound when no such record is readable.
    func updatePeer(expectedPublic: [UInt8], peer: [UInt8]?) -> OSStatus {
        guard case .ok(let r) = load() else { return errSecItemNotFound }
        defer { r.erase() }
        guard r.localPublic == expectedPublic, let next = r.withPeer(peer) else { return errSecItemNotFound }
        defer { next.erase() }
        return save(next)
    }

    @discardableResult
    func clear() -> OSStatus { SecItemDelete(base as CFDictionary) }

    /// After the install check: is a trust item there (readable or not)? True also when the check cannot run yet, so
    /// that the caller tries to make the pairing (which then reports the Keychain as unavailable).
    @MainActor
    static func hasStoredTrust(log: (String) -> Void) -> Bool {
        guard let id = InstallCheck.run(log: log) else { return true }
        if case .absent = KeychainTrustStore(installId: id).load() { return false }
        return true
    }
}

/// The install id (InstallBinding.swift): 16 random bytes in a file of the app's own container, excluded from
/// backups and readable after the first unlock. A delete and reinstall removes the container; a restore of a backup
/// (on this phone or another) does not bring the file back; an app update keeps it.
struct InstallIdFile {
    static let name = "sc-install-id-v1"
    let url: URL?

    init(_ fileManager: FileManager = .default) {
        url = (try? fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))?
            .appendingPathComponent(Self.name, isDirectory: false)
    }

    func read(_ fileManager: FileManager = .default) -> InstallIdState {
        guard let url else { return .unreadable }
        guard fileManager.fileExists(atPath: url.path) else { return .absent }
        guard let data = try? Data(contentsOf: url) else { return .unreadable } // e.g. still protected: before first unlock
        return .present([UInt8](data))
    }

    /// Writes a new random id (excluded from backups); nil when it cannot.
    func writeNew() -> [UInt8]? {
        guard var url else { return nil }
        var id = [UInt8](repeating: 0, count: InstallBinding.idBytes)
        guard SecRandomCopyBytes(kSecRandomDefault, id.count, &id) == errSecSuccess else { return nil }
        do {
            try Data(id).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
            return id
        } catch {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }
}

/// The app's own check, once per process, before any stored trust is used (DECISIONS D15: not left to the Keychain's
/// default behaviour). It reads the install id and the Keychain item's binding, decides with `InstallBinding.decide`,
/// deletes a record that is not this install's, and logs what it found and did. Never logs an id or the record.
@MainActor
enum InstallCheck {
    private static var installId: [UInt8]?

    /// This install's id, or nil while the check cannot decide (logged) or could not write a new id.
    static func run(store: KeychainTrustStore = KeychainTrustStore(installId: nil), file: InstallIdFile = InstallIdFile(),
                    log: (String) -> Void) -> [UInt8]? {
        if let installId { return installId }
        UserDefaults.standard.removeObject(forKey: KeychainTrustStore.legacyInstallMarker)
        let id = file.read()
        let (record, status) = store.peek()
        var current: [UInt8]?
        if case .present(let b) = id { current = b }
        switch InstallBinding.decide(id, record) {
        case .wait:
            log("pairing: install check deferred: the install id or the Keychain cannot be read now (Keychain status \(status))")
            return nil
        case .keep:
            log("pairing: install check: the stored trust belongs to this install")
        case .nothingStored:
            log("pairing: install check: this install, no stored trust")
        case .clear(let reason, let newInstallId):
            if case .present = record {
                let deleted = store.clear()
                log("pairing: install check: stored trust found and deleted by the app: \(reason.rawValue) (status \(deleted))")
            } else {
                log("pairing: install check: no stored trust; \(reason.rawValue)")
            }
            if newInstallId {
                guard let fresh = file.writeNew() else {
                    log("pairing: install check: could not write a new install id")
                    return nil
                }
                current = fresh
                log("pairing: install check: new install id written (excluded from backups)")
            }
        }
        installId = current
        return current
    }
}

/// The companion's pairing (ADR-0007 rev 2; spec §11), mirroring GatewayPairing.kt: its static key and the paired
/// gateway's key in the Keychain (bound to this install), the `PairingFlow` states, the `PairingAttempt` a scan fills,
/// and the `CompanionNoiseKeyring` the LK1 session authenticates with. A PAIRING's pin is stored when its session
/// finished key confirmation, and only then: no person compares a code and no switch confirms one (owner, 2026-12-04).
/// Logs states only: never key material or the QR text.
///
/// Key lifetime (DECISIONS D19 item 4): this object keeps only public keys. The companion's static private key is read
/// from the Keychain for each handshake and zeroed once the handshake object exists, and for each change of the stored
/// pairing; if the Keychain item can no longer be read while the app runs, handshakes are refused (fail closed).
@MainActor
@Observable
final class CompanionPairing {
    private(set) var state: PairingState
    /// When the scanned payload runs out (for the countdown).
    private(set) var deadline: Date?
    private(set) var lastProblem: String?
    /// Closes the current link session (the session model stops the driver).
    @ObservationIgnored var closeSession: () -> Void = {}
    /// Unpair while PAIRED (`.sendRevoke`; ADR-0007 decision 10 amendment, PROPOSED): Revoke in the running session before
    /// `closeSession` stops it (the session model calls `LinkDriver.sendRevokeIfOpen`, which sends it only in READY or
    /// DEGRADED of an authenticated session).
    @ObservationIgnored var sendRevoke: () -> Void = {}

    @ObservationIgnored let keyring: CompanionNoiseKeyring
    @ObservationIgnored private let flow: PairingFlow
    /// This companion's static public key; the private key stays in the Keychain (`store`).
    @ObservationIgnored private let localPublic: [UInt8]
    /// Whether the stored trust holds a paired gateway.
    @ObservationIgnored private var peerStored: Bool
    @ObservationIgnored private let store: KeychainTrustStore
    @ObservationIgnored private let log: (String) -> Void
    @ObservationIgnored private var timeout: Task<Void, Never>?

    /// Nil when the Keychain does not answer or no key can be made (the error is logged).
    init?(log: @escaping (String) -> Void) {
        guard let installId = InstallCheck.run(log: log) else { return nil }
        let store = KeychainTrustStore(installId: installId)
        self.store = store
        self.log = log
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
        defer { record.erase() }
        let localPublic = record.localPublic
        self.localPublic = localPublic
        peerStored = record.peerPublic != nil
        flow = PairingFlow(initial)
        state = initial
        let monotonicMs = { Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000) }
        keyring = CompanionNoiseKeyring(
            localPrivateKey: {
                let key = store.localPrivateKey(expectedPublic: localPublic)
                if key == nil { log("pairing: the stored companion key could not be read: handshake refused") }
                return key
            },
            attempt: PairingAttempt(now: monotonicMs), pinnedPeer: record.peerPublic.map { Data($0) })
        log("pairing state \(initial.rawValue); trust in the Keychain (this device only, after first unlock, bound to this install)")
    }

    private static func newRecord(_ store: KeychainTrustStore, _ log: (String) -> Void, _ why: String) -> TrustRecord? {
        guard var kp = try? generateStaticKeypair() else {
            log("pairing: could not make a companion key")
            return nil
        }
        defer { kp.privateKey.resetBytes(in: 0..<kp.privateKey.count) } // the record keeps its own copy
        guard let r = TrustRecord(role: .companion, localPrivate: [UInt8](kp.privateKey), localPublic: [UInt8](kp.publicKey)) else {
            log("pairing: could not make a companion key")
            return nil
        }
        let status = store.save(r)
        log("pairing: \(why)" + (status == errSecSuccess ? "" : " (Keychain save status \(status))"))
        return r
    }

    /// The keyring is worth a session: paired, or a scanned payload waiting for its PAIRING.
    var canAuthenticate: Bool {
        state == .paired || state == .pendingLocalConsent
    }

    /// A QR was scanned (camera or the debug launch argument): hold its payload and start the attempt.
    @discardableResult
    func scanned(_ text: String) -> Bool {
        guard flow.state != .paired else {
            problem("already paired: unpair first")
            return false
        }
        if flow.state == .pendingLocalConsent { apply(.cancel) }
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
    func unpair() { apply(.unpair) }

    /// The gateway unpaired and said so with an authenticated Revoke on this pairing's session (ADR-0007 decision 10
    /// amendment, PROPOSED). The caller has checked `PeerRevokeGate` first. The flow accepts it only from PAIRED: the pin
    /// is forgotten (the same `.forgetPeer` as Unpair: from memory and from the stored record; this iPhone's own key and
    /// the Keychain item's protection are untouched) and the session is closed. Nothing else is deleted here. Returns
    /// whether the flow accepted it.
    @discardableResult
    func peerRevoked() -> Bool { apply(.peerRevoked) != nil }

    /// The LK1 session of a PAIRING reached READY: the gateway's first transport record opened with the key the QR
    /// named, so the gateway proved its static key and the PSK. The pairing is committed now (`.persistPeer`).
    /// `check` is the handshake check (PAIRING.md section 6), already logged by the link: not used here.
    func keyConfirmed(_ check: String) {
        apply(.keyConfirmed)
    }

    /// Stores the paired gateway's key, or forgets it (`peer` nil); the private key is read only for this call.
    private func storePeer(_ peer: [UInt8]?) {
        let status = store.updatePeer(expectedPublic: localPublic, peer: peer)
        if status == errSecSuccess {
            peerStored = peer != nil
        } else {
            log("pairing: the pairing change was not stored (Keychain status \(status))")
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
            case .sendRevoke:
                sendRevoke() // before .forgetPeer and .closeSession: Revoke leaves before the Close
            case .eraseAttempt:
                keyring.attempt.cancel()
            case .forgetPeer:
                keyring.unpair()
                if peerStored { storePeer(nil) }
            case .closeSession:
                closeSession()
            case .persistPeer:
                if let peer = keyring.pinnedPeerKey {
                    storePeer([UInt8](peer))
                } else {
                    log("pairing: no pinned gateway to store")
                }
            case .clearTrust:
                store.clear()
            }
        }
        // A pin that was not stored never outlives the attempt (the keyring pins at key confirmation, just before
        // the session's READY commits it).
        let attemptOver = t.to != .pendingLocalConsent && t.to != .paired
        if attemptOver && !peerStored && keyring.pinned {
            keyring.unpair()
            closeSession()
        }
        if t.to != .pendingLocalConsent {
            timeout?.cancel()
            timeout = nil
            deadline = nil
        }
        state = t.to
        log("pairing \(t.from.rawValue) -> \(t.to.rawValue)" + (t.actions.isEmpty ? "" : " (\(t.actions.map(\.rawValue).joined(separator: ", ")))"))
        return t
    }
}

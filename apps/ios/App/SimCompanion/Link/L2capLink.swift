import CoreBluetooth
import Foundation
import SimCompanionProtocol

// L2CAP channels on the iPhone (ADR-0008 PROPOSED; LINK.md 5.3; WS-W): the connect port of L2capCompanionChannels
// over the control link's peripheral, and the debug BULK probe's echo. Main queue only, like BLECentralTransport.
// Compiled by CI and on the Mac (CoreBluetooth); never run on a phone yet.

/// `L2capConnectPort` over the current GATT control link: `openL2CAPChannel(psm)` on its peripheral, and the
/// `peripheral(_:didOpen:error:)` it forwards matched back by PSM. Without a ready control link nothing opens.
final class CentralL2capConnector: L2capConnectPort {
    private final class Pending: ConnectAttempt {
        let done: (ChannelStream?, String?) -> Void
        var cancelled = false
        init(_ done: @escaping (ChannelStream?, String?) -> Void) { self.done = done }
        func cancel() { cancelled = true }
    }

    /// The control link's transport while it is READY (set and cleared by CentralLinkPort).
    weak var transport: BLECentralTransport?
    private var pending: [Int: Pending] = [:]

    func connect(psm: Int, done: @escaping (ChannelStream?, String?) -> Void) -> ConnectAttempt {
        dispatchPrecondition(condition: .onQueue(.main))
        let a = Pending(done)
        if let old = pending[psm], !old.cancelled {
            later { if !a.cancelled { a.done(nil, "an open to psm \(psm) is already pending") } }
            return a
        }
        guard let t = transport, t.openL2CAPChannel(psm: psm) else {
            later { if !a.cancelled { a.done(nil, "no ready control link") } }
            return a
        }
        pending[psm] = a
        return a
    }

    /// Forwarded from the control link's `peripheral(_:didOpen:error:)`.
    func opened(_ channel: CBL2CAPChannel?, _ error: Error?) {
        dispatchPrecondition(condition: .onQueue(.main))
        // CoreBluetooth names the PSM only on success; a failure goes to the oldest pending open.
        guard let psm = channel.map({ Int($0.psm) }) ?? pending.keys.sorted().first,
              let a = pending.removeValue(forKey: psm) else {
            return // nobody asked for it: the channel object is released here, which closes it
        }
        guard !a.cancelled else { return }
        guard let channel, error == nil else {
            return a.done(nil, "open failed: \(error.map { "\($0.localizedDescription)" } ?? "no channel")")
        }
        let s = L2CAPChannelTransport(queue: .main)
        s.attach(channel)
        a.done(s, nil)
    }

    /// The control link ended: every pending open fails (the manager has ended the channels already).
    func linkGone() {
        let all = pending.values
        pending.removeAll()
        for a in all where !a.cancelled { a.done(nil, "control link lost") }
    }

    private func later(_ work: @escaping () -> Void) {
        let task = MainQueueTask(work)
        DispatchQueue.main.async { task.run() }
    }
}

#if DEBUG
/// Debug builds only, with `-sc_l2cap_probe_echo YES` (lk1-l2cap-run.sh): accepts the gateway's BULK offers and echoes
/// every record unchanged (synthetic bytes from the gateway's probe). With `-sc_l2cap_probe_stale YES` the second BULK
/// offer is opened with the first offer's id, so the gateway must refuse it at message 1 (the "stale offer" case).
/// Logs counts and sizes only, never record bytes or keys.
final class L2capProbeEcho: ChannelHandler {
    private let log: (String) -> Void
    private var records = 0
    private var bytes = 0
    private(set) var lastOfferId: [UInt8]?
    private var staleUsed = false
    let stale: Bool

    static var requested: Bool { UserDefaults.standard.bool(forKey: "sc_l2cap_probe_echo") }

    init(stale: Bool = UserDefaults.standard.bool(forKey: "sc_l2cap_probe_stale"), log: @escaping (String) -> Void) {
        self.stale = stale
        self.log = log
    }

    /// The BULK acceptor: every offer gets this echo; one offer (after a first channel) is opened with a stale id.
    func install(on channels: L2capCompanionChannels) {
        channels.setAcceptor(.bulk) { [weak self, weak channels] offer in
            guard let self else { return nil }
            if self.stale, !self.staleUsed, let prev = self.lastOfferId {
                self.staleUsed = true
                channels?.useOfferIdOnceForTest(prev)
            }
            self.log("L2CAP probe echo accepting BULK psm=\(offer.psm)")
            return self
        }
    }

    func channelBound(_ channel: L2capChannel) {
        records = 0
        bytes = 0
        lastOfferId = channel.offerId
        log("L2CAP probe echo bound")
    }

    func channelRecord(_ channel: L2capChannel, _ record: [UInt8]) {
        records += 1
        bytes += record.count
        let ok = channel.send(record)
        log("L2CAP probe echo n=\(records) size=\(record.count)\(ok ? "" : " NOT SENT")")
    }

    func channelClosed(_ channel: L2capChannel, _ end: ChannelEnd) {
        log("L2CAP probe echo closed records=\(records) bytes=\(bytes): \(end)")
    }
}
#endif

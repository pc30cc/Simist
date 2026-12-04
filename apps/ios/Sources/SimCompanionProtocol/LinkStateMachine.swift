// LK1 link lifecycle state machine (packages/protocol/LINK.md; master spec section 10).
//
// Pure and deterministic. It owns no clock, transport, crypto or storage: the driver performs
// all I/O, arms the timer for the current timed state (durations in `LinkPolicy`), and feeds
// results back as `LinkEvent`s. The machine returns the next state, the actions the driver must
// take, and the user-facing indication.
//
// Asynchronous results carry the session epoch under which the driver started the work. The
// epoch increments whenever a fresh connection attempt begins (entering CONNECTING, or a
// successful reconnect re-entering AUTHENTICATING). An event whose epoch no longer matches is
// ignored as stale, so a superseded connection's late callbacks cannot mutate the new session
// (spec section 10: "A previous session's tasks must not mutate the new session").

/// Raw values mirror constants.json `link.states`.
public enum LinkState: String, CaseIterable, Sendable {
    case disconnected = "DISCONNECTED"
    case discovering = "DISCOVERING"
    case connecting = "CONNECTING"
    case authenticating = "AUTHENTICATING"
    case negotiating = "NEGOTIATING"
    case ready = "READY"
    case degraded = "DEGRADED"
    case reconnecting = "RECONNECTING"
    case revoked = "REVOKED"
}

/// The timed phase a state represents; raw values mirror constants.json `link.phases`.
public enum LinkPhase: String, CaseIterable, Sendable {
    case discovery = "DISCOVERY"
    case connect = "CONNECT"
    case authenticate = "AUTHENTICATE"
    case negotiate = "NEGOTIATE"
}

public enum LinkEvent: Equatable, Sendable {
    // User- or app-driven. Always evaluated against the current epoch (pass eventEpoch = nil).
    case startDiscovery
    case stop
    case revoked

    // Transport- or handshake-driven. The driver tags each with the epoch it was started under.
    case peerFound
    case connected
    case authenticated
    case negotiated
    case qualityDropped
    case qualityRecovered
    case linkLost
    case reconnectSucceeded
    case reconnectExhausted

    /// The timer armed for the current state fired.
    case timeout

    /// A definitive (non-transient) failure of a phase.
    case failed(LinkPhase)
}

public enum LinkAction: String, Sendable {
    case startScan, stopScan, openConnection, beginHandshake, beginNegotiation
    case enterReady, scheduleReconnect, cleanup, eraseTrust
}

public enum LinkIndication: String, Sendable {
    case searching, connecting, connected, degraded, reconnecting, disconnected, revoked
}

public enum LinkRejection: String, Sendable {
    case illegalTransition, staleEpoch, terminal
}

public struct LinkOutcome: Equatable, Sendable {
    public let accepted: Bool
    public let from: LinkState
    public let to: LinkState
    public let actions: [LinkAction]
    public let indication: LinkIndication?
    public let rejection: LinkRejection?
}

public final class LinkStateMachine {
    public private(set) var state: LinkState
    public private(set) var epoch: Int64 = 0

    public init(initial: LinkState = .disconnected) {
        self.state = initial
    }

    private func reject(_ reason: LinkRejection) -> LinkOutcome {
        LinkOutcome(accepted: false, from: state, to: state, actions: [], indication: nil, rejection: reason)
    }

    private func go(_ to: LinkState, _ actions: [LinkAction], _ indication: LinkIndication?, bumpEpoch: Bool = false) -> LinkOutcome {
        let from = state
        if bumpEpoch { epoch += 1 }
        state = to
        return LinkOutcome(accepted: true, from: from, to: to, actions: actions, indication: indication, rejection: nil)
    }

    /// Resources to release when leaving `s` on stop/revoke/teardown.
    private func cleanupFor(_ s: LinkState) -> [LinkAction] {
        s == .discovering ? [.stopScan, .cleanup] : [.cleanup]
    }

    /// Apply `event`. `eventEpoch` is the epoch the driver recorded when it began the async work
    /// that produced the event; pass nil for user-driven events. A non-nil epoch that no longer
    /// equals `epoch` is ignored as stale and nothing changes.
    @discardableResult
    public func accept(_ event: LinkEvent, eventEpoch: Int64? = nil) -> LinkOutcome {
        if let e = eventEpoch, e != epoch { return reject(.staleEpoch) }

        // Global transitions valid from any state (except where noted).
        switch event {
        case .revoked:
            return state == .revoked
                ? reject(.illegalTransition)
                : go(.revoked, cleanupFor(state) + [.eraseTrust], .revoked, bumpEpoch: true)
        case .stop:
            return state == .disconnected
                ? reject(.illegalTransition)
                : go(.disconnected, cleanupFor(state), .disconnected, bumpEpoch: true)
        default:
            break
        }

        switch state {
        case .disconnected:
            switch event {
            case .startDiscovery: return go(.discovering, [.startScan], .searching)
            default: return reject(.illegalTransition)
            }

        case .discovering:
            switch event {
            case .peerFound: return go(.connecting, [.stopScan, .openConnection], .connecting, bumpEpoch: true)
            case .timeout: return go(.disconnected, [.stopScan, .cleanup], .disconnected)
            default: return reject(.illegalTransition)
            }

        case .connecting:
            switch event {
            case .connected: return go(.authenticating, [.beginHandshake], .connecting)
            case .timeout, .linkLost: return go(.reconnecting, [.scheduleReconnect], .reconnecting)
            case .failed(let phase):
                return phase == .connect
                    ? go(.reconnecting, [.scheduleReconnect], .reconnecting)
                    : reject(.illegalTransition)
            default: return reject(.illegalTransition)
            }

        case .authenticating:
            switch event {
            case .authenticated: return go(.negotiating, [.beginNegotiation], .connecting)
            // A crypto/peer failure is definitive: discard state, do not retry with the same state.
            case .failed(let phase):
                return phase == .authenticate
                    ? go(.disconnected, [.cleanup], .disconnected)
                    : reject(.illegalTransition)
            // A timeout or dropped link is transient: reconnect and re-authenticate fresh.
            case .timeout, .linkLost: return go(.reconnecting, [.scheduleReconnect], .reconnecting)
            default: return reject(.illegalTransition)
            }

        case .negotiating:
            switch event {
            case .negotiated: return go(.ready, [.enterReady], .connected)
            // Version incompatibility (NV1 rejection) is definitive.
            case .failed(let phase):
                return phase == .negotiate
                    ? go(.disconnected, [.cleanup], .disconnected)
                    : reject(.illegalTransition)
            case .timeout, .linkLost: return go(.reconnecting, [.scheduleReconnect], .reconnecting)
            default: return reject(.illegalTransition)
            }

        case .ready:
            switch event {
            case .qualityDropped: return go(.degraded, [], .degraded)
            case .linkLost: return go(.reconnecting, [.scheduleReconnect], .reconnecting)
            default: return reject(.illegalTransition)
            }

        case .degraded:
            switch event {
            case .qualityRecovered: return go(.ready, [], .connected)
            // The degraded-grace timer expired: force a clean reconnect.
            case .timeout, .linkLost: return go(.reconnecting, [.scheduleReconnect], .reconnecting)
            default: return reject(.illegalTransition)
            }

        case .reconnecting:
            switch event {
            // Transport re-established: always start a fresh authenticated session.
            case .reconnectSucceeded: return go(.authenticating, [.beginHandshake], .connecting, bumpEpoch: true)
            case .reconnectExhausted: return go(.disconnected, [.cleanup], .disconnected)
            default: return reject(.illegalTransition)
            }

        // Terminal: only stop (handled above) leaves REVOKED, by returning to DISCONNECTED for re-pairing.
        case .revoked:
            return reject(.terminal)
        }
    }
}

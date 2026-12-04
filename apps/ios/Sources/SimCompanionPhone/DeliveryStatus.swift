// What a message row says about its delivery (WS-I). The steps keep their own meanings (MESSAGES.md §5.2): handed to
// the link, accepted by the Android phone, submitted to the network, sent (reported), delivered (reported). None of
// them is shown as a general "success", and an unknown outcome is never shown as sent.

import Foundation
import SimCompanionCommands
import SimCompanionProtocol

public enum DeliveryStatus: Equatable, Sendable {
    case sending
    case accepted
    case submitted
    case sent
    case delivered
    /// Partly delivered or partly failed multipart message: counts of parts.
    case partial(delivered: UInt32, failed: UInt32, of: UInt32)
    case failed(CommandIssue)
    case notSent(CommandIssue)
    /// The Android phone could not say whether it was sent, or this iPhone got no answer in time. Never resent.
    case unknown(CommandIssue)
    /// A message the Android phone itself sent or holds (no operation of this iPhone): from its box.
    case box(SCv1_SmsBox)
    /// A received message.
    case received

    /// The key in Localizable.strings (`messages.status.*`).
    public var key: String {
        switch self {
        case .sending: return "messages.status.sending"
        case .accepted: return "messages.status.accepted"
        case .submitted: return "messages.status.submitted"
        case .sent: return "messages.status.sent"
        case .delivered: return "messages.status.delivered"
        case .partial: return "messages.status.partial"
        case .failed: return "messages.status.failed"
        case .notSent: return "messages.status.not_sent"
        case .unknown: return "messages.status.unknown"
        case .box(let b):
            switch b {
            case .sent: return "messages.status.sent"
            case .failed: return "messages.status.failed"
            case .outbox, .queued: return "messages.status.queued"
            case .draft: return "messages.status.draft"
            default: return "messages.status.other"
            }
        case .received: return "messages.status.received"
        }
    }

    /// The issue to show under the row, if any.
    public var issue: CommandIssue? {
        switch self {
        case .failed(let i), .notSent(let i), .unknown(let i): return i
        default: return nil
        }
    }

    /// From this iPhone's operation, when it has one; else from the gateway's box.
    public static func of(_ item: ThreadItem, operation: TrackedOperation?) -> DeliveryStatus {
        if let op = operation { return of(op) }
        switch item {
        case .listed(let m): return m.box == .inbox ? .received : .box(m.box)
        case .outgoing: return .unknown(.outcomeUnknown) // the operation is gone: never claim it was sent
        }
    }

    public static func of(_ op: TrackedOperation) -> DeliveryStatus {
        switch op.phase {
        case .sending: return .sending
        case .accepted: return .accepted
        case .submitted: return .submitted
        case .sentReported, .deliveryReported, .completed:
            if op.segmentCount > 1, op.segmentsFailed > 0 || (op.phase == .deliveryReported && op.segmentsDelivered < op.segmentCount) {
                return .partial(delivered: op.segmentsDelivered, failed: op.segmentsFailed, of: op.segmentCount)
            }
            return op.phase == .deliveryReported ? .delivered : .sent
        case .failed(let i), .refused(let i): return .failed(i)
        case .notSent(let i): return .notSent(i)
        case .outcomeUnknown: return .unknown(.outcomeUnknown)
        case .noAnswer: return .unknown(.noAnswer)
        }
    }
}

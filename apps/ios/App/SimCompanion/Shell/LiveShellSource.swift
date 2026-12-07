// The live Android phone behind the product shell (D17-UI-PLAN.md sections 2, 4 and 6): the app's one link session
// (`CompanionLinkService.shared.session`) and its `PhoneCenter`. Debug builds only, like the LK1 session itself and
// every entry to the shell: a release build has no link session and no way to open the shell (the shell views still
// compile into Release; scripts/check-ios-release-compile.sh). scripts/check-shell-ui.sh (class debug_only) fails on
// `CompanionLinkService` or `LiveShellSource` outside an `#if DEBUG` region of the shell.
//
// What it reads, and how SwiftUI sees it change:
// - "Linked" is `CommandClient.connected` (authenticated session of the stored pairing), never READY plus PAIRED alone
//   (`LinkBadge`). `CommandClient` is not observable: every read of `commands` goes through `session.commandsVersion`
//   first, which the session bumps whenever the command client changes, as the development screens do.
// - The status is `commands.deviceStatus` itself, nil before the first one and after "Delete copies": nil is
//   "Checking with your Android phone", never "Not shared" (`PhoneCenter.serves` would read nil as empty).
// - Messages, calls and contacts are `PhoneCenter.store`, read after `phone.version`.
// - Whether the LK1 session runs is `session.running`: false after Stop on the development screens, and then the link
//   status is "Link stopped on this iPhone", never "Looking" (U7 review R1).
// - Bluetooth access is `CBManager.authorization`, which is not observable: the shell reads it again when the app
//   becomes active.
// The link status itself is reduced once per process by `LiveLinkStatus`.
//
// Actions go to the same calls the development screens use, pairing included (`ShellPairing`, the shell's pair step).
// "Delete copies from this iPhone" is refused during a call and while an operation waits for its outcome (U10,
// `DeleteCopies`); "Forget this phone" is the development path's own `LinkSessionModel.unpair()`. "Delete copies" runs
// `PhoneCenter.clear()`, the unpair wipe: with main's switch 3 on (opt-in contacts build) it also removes the list in
// the Contacts app and turns that switch off (logged with reason=unpair), and calls already in the Phone app's Recents
// (switch 2) stay; the shell's confirmations say both (`CopiesOutsideApp`).
// Emergency numbers never get here (`ShellSource.call(_:sim:)` routes them to this iPhone's own Phone app first), and a
// service code is never dialled from the shell (U9).
//
// NF-3 (owner decision D38): the shell's thread and Recents views on display (`ShellReadScreens`) go to `PhoneCenter`'s
// own screen counts (`screenAppeared` / `screenDisappeared`, `ShownScreens`), with the development views': reading a
// thread or seeing the missed calls in the shell clears the unread counts, sets the app badge and removes the delivered
// notices as the development screens do.

#if DEBUG
import CoreBluetooth
import Foundation
import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import SimCompanionShell

@MainActor
final class LiveShellSource: ShellSource {
    let session: LinkSessionModel

    init(session: LinkSessionModel) {
        self.session = session
    }

    let isSample = false

    var phone: PhoneCenter { session.phone }

    var store: ConversationStore {
        let _ = session.phone.version
        return session.phone.store
    }

    var deviceStatus: SCv1_DeviceStatus? {
        let _ = session.commandsVersion
        return session.commands.deviceStatus
    }

    var commandsConnected: Bool {
        let _ = session.commandsVersion
        return session.commands.connected
    }

    var linkState: LinkState { LinkState(rawValue: session.state) ?? .disconnected }

    /// The stored pairing's state. Before the first unlock after a restart the stored pairing cannot be read; that is
    /// never taken for a missing pairing (`LinkSessionModel.trustUnreadable`): the iPhone is still paired and looks.
    var pairingState: PairingState {
        if let pairing = session.pairing { return pairing.state }
        return session.trustUnreadable ? .paired : .unpaired
    }

    var badge: LinkBadge {
        LinkBadge.of(link: linkState, pairing: pairingState, commandsConnected: commandsConnected)
    }

    var featureContext: FeatureContext {
        .live(linked: badge == .linked, served: deviceStatus.map { Set($0.features) })
    }

    /// The inputs of the link status (`CompanionStatusReducer`, held by `LiveLinkStatus`). `running` is false after
    /// Stop on the development screens: a stopped session looks for nothing (U7 review R1).
    var linkInputs: LinkInputs {
        LinkInputs(bluetooth: Self.bluetoothAccess(), link: linkState, pairing: pairingState,
                   commandsConnected: commandsConnected, sessionRunning: session.running)
    }

    /// `PhoneCenter.lastIssue`: set by the action just performed (cleared when it was handed over).
    var lastIssue: CommandIssue? { phone.lastIssue }

    /// From this iPhone's operation for the message (live progress), else from the Android phone's box.
    func deliveryStatus(_ item: ThreadItem) -> DeliveryStatus {
        let _ = phone.version
        let _ = session.commandsVersion
        return DeliveryStatus.of(item, operation: item.operationID.flatMap { phone.commands.operations[$0] })
    }

    /// "Load older messages" and its states, as the development screen offers them: only while the command session is
    /// up and the Android phone shares messages.
    var olderFooter: OlderFooter? {
        let _ = phone.version
        guard commandsConnected, phone.serves(.smsSync) else { return nil }
        return ThreadListPresenter.footer(phone.store.olderMessages(client: phone.commands),
                                          syncCapped: phone.reachedHistoryCap(.sms))
    }

    /// The last Ping round trip of the LK1 session (`LinkSessionModel.lastRttMs`, measured while READY and in front);
    /// Help shows it only while "Linked" (`ConnectionCheck`).
    var roundTripMs: Double? { session.lastRttMs }

    /// Whether "Delete copies from this iPhone" may run now (`DeleteCopies`): not during a call on the Android phone or
    /// one being placed, nor while an operation still waits for its outcome, which `PhoneCenter.clear()` would forget.
    /// The operations' deadlines are on the command client's clock (uptime milliseconds, `LinkSessionModel.commands`).
    var deleteCopies: DeleteCopiesDecision {
        let _ = session.commandsVersion
        let _ = phone.version
        let commands = phone.commands
        return DeleteCopies.decide(liveCalls: commands.calls.count, dialing: phone.dialingNumber != nil,
                                   operations: operationSnapshots, nowMs: Self.commandClockMs(),
                                   linked: badge == .linked)
    }

    /// When a refusal for an operation in flight ends by itself. A sent SMS waiting for its delivery report changes
    /// nothing in the command client when its final deadline passes, so Copied data waits for this (U10 review R2).
    var deleteCopiesRecheck: DeleteCopiesRecheck? {
        let _ = session.commandsVersion
        let _ = phone.version
        return DeleteCopies.recheck(operations: operationSnapshots, nowMs: Self.commandClockMs())
    }

    /// The copies main's D22 switches put outside this app (`CopiesOutsideApp`; reviews SEC-R2-1, HC2-1, HC2-3): switch 2
    /// as it works (`callsInPhoneRecents` is on only with switch 1), and switch 3 as shown in the opt-in contacts build.
    /// Switch 2 is read as stored, not as CallKit last answered: what is already in Recents stays there either way.
    var copiesOutsideApp: CopiesOutsideApp {
        CopiesOutsideApp(callsInPhoneApp: phone.callsInPhoneRecents,
                         contactsInContactsApp: phone.contactsProvider.available && phone.contactsProvider.isOn)
    }

    private var operationSnapshots: [OperationSnapshot] {
        phone.commands.operations.values.map { OperationSnapshot(phase: $0.phase, finalDeadlineMs: $0.finalDeadlineMs) }
    }

    /// The command client's clock: uptime milliseconds.
    private static func commandClockMs() -> UInt64 { DispatchTime.now().uptimeNanoseconds / 1_000_000 }

    func perform(_ action: ShellAction) -> ShellActionOutcome {
        switch action {
        case .call(let number, let sim):
            // Only a number is dialled from the shell: `PhoneCenter.dial` would send a service code as USSD, and the
            // shell sends none (the keypad shows the USSD reason instead).
            switch NumberShape.of(number) {
            case .dialable: break
            case .serviceCode, .invalidServiceCode: return .unavailable(.issueServiceCodeRefused)
            case .empty, .invalid: return .unavailable(.issueInvalidNumber)
            }
            phone.dial(number, sim: sim)
            return .handedOver
        case .sendText(let to, let body, let sim):
            return phone.sendMessage(to: to, body: body, sim: sim) ? .handedOver : .unavailable(nil)
        case .deleteCopies:
            switch deleteCopies {
            case .refused(let reason):
                return .unavailable(reason)
            case .allowed(let refreshAfter):
                phone.clear()
                if refreshAfter { phone.refresh() }
                return .handedOver
            }
        case .forgetPhone:
            session.unpair()
            return .handedOver
        case .refresh:
            phone.refresh()
            return .handedOver
        case .loadOlderMessages:
            phone.loadMore(.sms)
            return .handedOver
        }
    }

    /// NF-3: a shell screen on display or gone, counted with the development views' (`PhoneCenter.screenAppeared`).
    func readScreen(_ screen: ReadScreen, shown: Bool) {
        if shown { phone.screenAppeared(screen) } else { phone.screenDisappeared(screen) }
    }

    static func bluetoothAccess() -> BluetoothAccess {
        switch CBManager.authorization {
        case .allowedAlways: return .allowed
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }
}

/// The shell's pair step (U8) on the development path's own pairing: the same calls the development screen makes, so
/// the LK1 pairing transitions it logs are the same. `CompanionPairing` is observable (state, deadline, lastProblem).
extension LiveShellSource: ShellPairing {
    var pairingDeadline: Date? { session.pairing?.deadline }

    var pairingProblemSet: Bool { session.pairing?.lastProblem != nil }

    func pair(with text: String) {
        session.pair(with: text)
    }

    func cancelPairing() {
        session.cancelPairing()
    }
}
#endif

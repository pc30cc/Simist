// The in-app sample call preview (D17-UI-PLAN.md section 8, "Sample call preview"; COPY-RULES.md sections 5 and 6;
// step U11): what a call screen of the shell would show for an incoming call, drawn from the sample phone's made-up
// caller (`DemoDataset.sampleCall`), under the sample banner. Opened from Settings in the sample phone only
// ("Show a sample call", `SettingsPage.sampleCall`).
//
// It is a picture and nothing more:
// - It never uses CallKit, plays no ringtone or sound and opens no audio session (spec §15); its code names none of
//   them (scripts/check-shell-ui.sh, class demo).
// - Its buttons do nothing and say so ("Sample phone: no call was made."), like every other action of the sample phone;
//   a tap goes through the sample phone (`DemoShellSource.tapCallPreview`), which leaves its store as it is.
// - It says what it is ("A preview with made-up data. Nothing rings, no sound plays and no call is made.") and where a
//   real call's audio is today ("For now you talk on the Android phone."; call audio on this iPhone is "Not yet").
// - It is refused while a live call exists (`LiveCallRule.samplePreview`), so it never sits over a real call screen;
//   a live call that starts while it is open leaves the sample phone, and the preview with it (`LiveCallRule.mode`).
// - It is built only from a `DemoShellSource`, and only while that is the sample phone (`isSample`, checked like
//   `DemoShellSource.perform` does, whatever the flag says): no live source can give one.

import Foundation
import SimCompanionPhone

/// A button of the sample call preview. Each one does nothing and says so.
public enum DemoCallControl: String, Sendable, CaseIterable {
    case decline
    case answer

    public var title: ShellKey {
        switch self {
        case .decline: return .sampleCallDecline
        case .answer: return .sampleCallAnswer
        }
    }

    /// SF Symbol name.
    public var symbol: String {
        switch self {
        case .decline: return "phone.down.fill"
        case .answer: return "phone.fill"
        }
    }

    /// The round button's colour: icon tiles, whose white glyph has at least 3:1 (`ShellTokens.Tile`).
    public var tile: ShellColor {
        switch self {
        case .decline: return ShellTokens.Tile.alerts
        case .answer: return ShellTokens.Tile.calls
        }
    }
}

/// What the sample call preview shows.
public struct DemoCallPreview: Equatable, Sendable {
    /// The caller: the sample phone's contact name, else the number formatted for reading.
    public let title: RowTitle
    /// The number formatted for reading, in its left-to-right isolate (`PhoneFormat.display`), under a contact's name;
    /// nil when the title is the number.
    public let number: String?
    /// The SIM the call comes in on, when the sample phone reports more than one.
    public let sim: SimName?
    /// The avatar: initials as written and the tile colour (`ContactsPresenter`); empty initials draw a person glyph.
    public let initials: String
    public let avatarTile: Int
    /// "Incoming call".
    public let state: ShellKey
    /// "A preview with made-up data. Nothing rings, no sound plays and no call is made."
    public let note: ShellKey
    /// "For now you talk on the Android phone." (call audio on this iPhone is "Not yet": G2-MEDIA is open).
    public let audioNote: ShellKey
    /// Flagged as sample, from the source (`ListContext.sample`): the preview exists only in the sample phone.
    public let isSample: Bool
    public let controls: [DemoCallControl]

    init(call: DemoCall, context: ListContext, simRef: Data?) {
        title = context.title(number: call.number)
        if case .name = title {
            number = PhoneFormat.display(call.number, region: context.region)
        } else {
            number = nil
        }
        sim = simRef.flatMap { context.simBadge($0) }
        let written: String
        switch title {
        case .name(let name): written = name
        case .number, .label: written = ""
        }
        initials = ContactsPresenter.initials(written)
        avatarTile = ContactsPresenter.avatarTile(written)
        state = .callTypeIncoming
        note = .sampleCallNote
        audioNote = .reasonCallAudio
        isSample = context.sample
        controls = DemoCallControl.allCases
    }

    /// The preview of [dataset]'s sample call, or why it does not open: nil unless [context] is the sample phone's
    /// (`ListContext.sample`, which is the source's `isSample`); refused while a live call is shown ([liveCallShown],
    /// `LiveCallRule.liveCallShown`).
    static func opening(dataset: DemoDataset, context: ListContext, liveCallShown: Bool) -> DemoCallPreviewOpening? {
        guard context.sample else { return nil } // no preview outside the sample phone, whatever the source is
        if case .unavailable(let reason) = LiveCallRule.samplePreview(liveCallShown: liveCallShown) {
            return .refused(reason ?? .samplePreviewDuringCall)
        }
        let call = dataset.sampleCall
        let sims = dataset.deviceStatus.sims
        let simRef = sims.indices.contains(call.simIndex) ? sims[call.simIndex].simRef : nil
        return .show(DemoCallPreview(call: call, context: context, simRef: simRef))
    }
}

/// Whether the sample call preview opens.
public enum DemoCallPreviewOpening: Equatable, Sendable {
    case show(DemoCallPreview)
    /// Refused, with the reason the note shows (a live call exists).
    case refused(ShellKey)
}

extension DemoShellSource {
    /// The sample call preview, or why it does not open: refused while a live call is shown ([liveCallShown],
    /// `LiveCallRule.liveCallShown`); nil unless this is the sample phone (`isSample`, like `perform`).
    /// [region]: the iPhone's region for number formatting.
    public func callPreview(region: String?, liveCallShown: Bool) -> DemoCallPreviewOpening? {
        DemoCallPreview.opening(dataset: dataset, context: listContext(region: region), liveCallShown: liveCallShown)
    }

    /// What a tap on [control] of the sample call preview does: nothing, and the note says so ("Sample phone: no call
    /// was made."). The sample phone's store is left as it is; outside the sample phone nothing at all (like `perform`).
    public func tapCallPreview(_ control: DemoCallControl) -> ShellActionOutcome {
        guard isSample else { return .unavailable(nil) } // no command path, whatever the flag says
        return .sampleNothingDone(.sampleNoCall)
    }
}

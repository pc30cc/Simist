// NF-3 in the product shell (owner decision D38; read state and the app badge, docs/workstreams/WS-NF3.md): the shell's
// thread and Recents screens read texts and see missed calls as the development views do. Each such view reports
// what it shows while it is on display, and this bookkeeping turns those reports into what the read state is told
// (`ShellReadSink`, which every `ShellSource` is):
//
// - The live phone (`LiveShellSource`) passes each report to `PhoneCenter` as `screenAppeared` / `screenDisappeared`,
//   counted by the same `ShownScreens` as the development views, so a thread open in the shell and in a tapped notice's
//   sheet, or in two of the shell's views, is neither counted twice nor released early: a view's appearance is told
//   once, however often SwiftUI repeats it, and its disappearance only after its appearance was told.
// - The sample phone (`DemoShellSource`) has no command path and no `PhoneCenter`: it notes the report, and a screen
//   that appears reads its made-up store by the same rule (`ConversationStore.refreshReadState`), in memory only;
//   nothing reaches the live phone's read state, its notices or the app icon badge.
// - The shell's own sheets and overlays (the keypad, a composer, the pair step, the link details, the guided tour) cover
//   the screens under them, as a sheet of the development screens does: while one is open the screens count as gone,
//   and they are told again once the last one has closed. The call screen and a Phone-app call's SIM choice are
//   `PhoneCenter`'s own rule, for both surfaces.
// - A Recents view tells which list it shows (`MissedCallsList`): the call log, or, while the Android phone serves no
//   call log, the list of missed calls of its own (`RecentsMode`); a change of mode on screen is the old list going and
//   the new one appearing.
// Whether the app is in front is `PhoneCenter`'s rule too (`applicationState`), for both surfaces.

import Foundation
import SimCompanionPhone

/// Where the shell's screen reports go (`ShellReadScreens`): the read state of the live Android phone's store
/// (`LiveShellSource` → `PhoneCenter`), or the sample phone's made-up store, in memory only (`DemoShellSource`).
@MainActor
public protocol ShellReadSink: AnyObject {
    /// [screen] is on display now ([shown]), or no longer (gone, or covered by the shell's own sheet).
    func readScreen(_ screen: ReadScreen, shown: Bool)
}

/// The shell's thread and Recents views on display, by view, and the shell's sheets over them. One per shell (its
/// `ShellModel`), main actor only. Every view that reads or sees passes its own token (a `UUID` kept in its state).
@MainActor
public final class ShellReadScreens {
    private let sink: any ShellReadSink
    /// What each view on display shows, in the order they appeared.
    private var screens: [(token: UUID, screen: ReadScreen)] = []
    /// The shell's sheets and overlays open now.
    private var covers: Set<UUID> = []

    public init(sink: any ShellReadSink) {
        self.sink = sink
    }

    /// A sheet or overlay of the shell is open over the screens: they are not on display.
    public var covered: Bool { !covers.isEmpty }

    /// The screens the views report now (each view's one screen), whether covered or not.
    public var reported: [ReadScreen] { screens.map(\.screen) }

    /// The shell's thread of [address]: the same conversation, and the same count, as the development `ThreadView` of
    /// the messages list (`Conversation.id`), never a notice sheet's.
    public static func thread(_ address: String) -> ReadScreen {
        .thread(PhoneFormat.matchKey(address), inNoticeSheet: false)
    }

    /// View [token] appeared showing [screen], or what it shows changed (a Recents view whose list changed with the
    /// call log served or not: the old list goes first). The same screen again from the same view is nothing new.
    public func show(_ screen: ReadScreen, by token: UUID) {
        if let i = screens.firstIndex(where: { $0.token == token }) {
            let old = screens[i].screen
            guard old != screen else { return } // appeared again without disappearing: told once
            screens.remove(at: i)
            if !covered { sink.readScreen(old, shown: false) }
        }
        screens.append((token, screen))
        if !covered { sink.readScreen(screen, shown: true) }
    }

    /// What view [token] shows changed while it may not be on display (SwiftUI tells a change also to a view in a tab
    /// that is not selected): only a view on display now shows the new screen.
    public func update(_ screen: ReadScreen, by token: UUID) {
        guard screens.contains(where: { $0.token == token }) else { return } // not on display: told when it appears
        show(screen, by: token)
    }

    /// View [token] is gone. A view whose appearance was never told releases nothing.
    public func hide(_ token: UUID) {
        guard let i = screens.firstIndex(where: { $0.token == token }) else { return }
        let old = screens.remove(at: i).screen
        if !covered { sink.readScreen(old, shown: false) }
    }

    /// Sheet or overlay [token] of the shell opened: the first one hides every screen under it.
    public func coverShown(_ token: UUID) {
        guard covers.insert(token).inserted else { return }
        guard covers.count == 1 else { return } // already covered
        for s in screens { sink.readScreen(s.screen, shown: false) }
    }

    /// Sheet or overlay [token] closed: once the last one has, the screens under them are on display again.
    public func coverHidden(_ token: UUID) {
        guard covers.remove(token) != nil else { return }
        guard covers.isEmpty else { return } // another one still covers them
        for s in screens { sink.readScreen(s.screen, shown: true) }
    }
}

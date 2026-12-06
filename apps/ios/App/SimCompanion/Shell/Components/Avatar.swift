// A contact's round avatar (D17-UI-PLAN.md section 8, "Contacts and detail"): initials as written (never upper-cased:
// Turkish dotted and dotless i) on one of the eight icon-tile colours, chosen by `ContactsPresenter.avatarTile` (a
// fixed hash of the name, the same on every launch and device). No photos. Hidden from VoiceOver: the name is next to
// it.

import SimCompanionShell
import SwiftUI

struct ShellAvatar: View {
    let initials: String
    /// `ContactsPresenter.avatarTile` (0 ..< `ContactsPresenter.avatarTiles`).
    let tile: Int
    var large = false
    @ScaledMetric(relativeTo: .body) private var rowSize = 40.0
    @ScaledMetric(relativeTo: .largeTitle) private var largeSize = 88.0

    /// The icon-tile colours, in `avatarTile` order.
    static let colours: [ShellColor] = [ShellTokens.Tile.calls, ShellTokens.Tile.messages, ShellTokens.Tile.contacts,
                                        ShellTokens.Tile.sim, ShellTokens.Tile.privacy, ShellTokens.Tile.help,
                                        ShellTokens.Tile.alerts, ShellTokens.Tile.settings]

    var body: some View {
        let size = CGFloat(large ? largeSize : rowSize)
        let colour = Self.colours[((tile % Self.colours.count) + Self.colours.count) % Self.colours.count]
        ZStack {
            Circle().fill(Color(shell: colour))
            if initials.isEmpty {
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.45, weight: .semibold))
            } else {
                Text(verbatim: initials)
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .minimumScaleFactor(0.5)
            }
        }
        .foregroundStyle(ShellTheme.tileGlyph)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

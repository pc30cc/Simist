// A status pill: a symbol and a word, never colour alone (spec §21; D17-UI-PLAN.md section 5). The tone colour draws
// the text and a thin outline on the card itself, so the text keeps the contrast the token tests check on cards.

import SwiftUI
import SimCompanionShell

struct StatusPill: View {
    let word: ShellKey
    let tone: StatusTone
    /// SF Symbol name; the tone's own symbol when nil.
    var symbol: String? = nil

    var body: some View {
        Label {
            Text(shell: word)
        } icon: {
            Image(systemName: symbol ?? Self.symbol(for: tone))
        }
        .font(.shellPill)
        .foregroundStyle(ShellTheme.tone(tone))
        .padding(.horizontal, ShellMetrics.grid * 2)
        .padding(.vertical, ShellMetrics.grid)
        .overlay {
            Capsule().strokeBorder(ShellTheme.tone(tone).opacity(0.6), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }

    static func symbol(for tone: StatusTone) -> String {
        switch tone {
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .danger: return "xmark.octagon.fill"
        case .neutral: return "circle.dashed"
        }
    }
}

// A status pill: a symbol and a word, never colour alone (spec §21; D17-UI-PLAN.md section 5). The tone colour draws
// the symbol and a thin outline; the word is in the primary text colour (the danger red for danger), light or dark,
// because the system's orange and green are too light for words on a light background (`ShellRole.toneText`, D36).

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
                .foregroundStyle(ShellTheme.toneText(tone))
        } icon: {
            Image(systemName: symbol ?? Self.symbol(for: tone))
                .foregroundStyle(ShellTheme.tone(tone))
        }
        .font(.shellPill)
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

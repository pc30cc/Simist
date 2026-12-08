// The "In testing" pills above a list that shows the Android phone's data (COPY-RULES.md sections 3 and 5: calls, texts,
// call history and contacts are "In testing", and the pill is never dropped to make a screen look finished; U9 review
// R4). One line per feature the list is about while it shows live data and actions (`ListContext.inTesting`, which the
// list passes; the list leaves the header out when that is empty, so no empty row is drawn): its name and its pill (a
// symbol and a word). Nothing for the sample phone, whose banner says what it is, and nothing for a feature that is not
// available now: the list's note or empty state gives its reason.

import SimCompanionShell
import SwiftUI

struct ShellInTestingHeader: View {
    /// `ListContext.inTesting` of the list's features.
    let features: [ShellFeature]

    var body: some View {
        VStack(alignment: .leading, spacing: ShellMetrics.grid * 2) {
            ForEach(features, id: \.self) { feature in
                if let title = feature.title, let word = FeatureAvailability.inTesting.pill {
                    line(title: title, pill: StatusPill(word: word, tone: FeatureAvailability.inTesting.tone))
                }
            }
        }
        .padding(.vertical, ShellMetrics.grid)
    }

    /// The feature's name and its pill in one line when they fit, else the pill under the name (large text).
    private func line(title: ShellKey, pill: StatusPill) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: ShellMetrics.grid * 2) {
                titleText(title)
                Spacer(minLength: ShellMetrics.grid * 2)
                pill
            }
            VStack(alignment: .leading, spacing: ShellMetrics.grid) {
                titleText(title)
                pill
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func titleText(_ title: ShellKey) -> some View {
        Text(shell: title)
            .font(.shell(.subheadline))
            .foregroundStyle(ShellTheme.textSecondary)
    }
}

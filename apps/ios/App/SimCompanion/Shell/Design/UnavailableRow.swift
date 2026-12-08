// A feature row with its state (D17-UI-PLAN.md sections 4 and 6): the feature's name, its pill (symbol and word) and,
// when it is not available, its one reason with an info symbol. Never a disabled toggle. Left-out features have no
// title and no row (`ShellFeature.title` is nil): `init?(feature:context:)` returns nil for them.

import SwiftUI
import SimCompanionShell

struct UnavailableRow: View {
    let title: ShellKey
    let availability: FeatureAvailability
    let reason: ShellKey?

    init(title: ShellKey, availability: FeatureAvailability, reason: ShellKey?) {
        self.title = title
        self.availability = availability
        self.reason = reason
    }

    /// The row of [feature] where [context] says what it shows; nil for a feature that is left out of the UI.
    init?(feature: ShellFeature, context: FeatureContext) {
        guard let title = feature.title else { return nil }
        let availability = feature.availability(context)
        guard availability != .leftOut else { return nil }
        self.init(title: title, availability: availability, reason: feature.reason(availability))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ShellMetrics.grid * 1.5) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: ShellMetrics.grid * 2) {
                    titleText
                    Spacer(minLength: ShellMetrics.grid * 2)
                    pill
                }
                VStack(alignment: .leading, spacing: ShellMetrics.grid) {
                    titleText
                    pill
                }
            }
            if let reason {
                Label {
                    Text(shell: reason)
                } icon: {
                    Image(systemName: "info.circle")
                }
                .font(.shell(.subheadline))
                .foregroundStyle(ShellTheme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: ShellMetrics.rowMin, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var titleText: some View {
        Text(shell: title)
            .font(.shellRow)
            .foregroundStyle(ShellTheme.textPrimary)
    }

    @ViewBuilder private var pill: some View {
        if let word = availability.pill {
            StatusPill(word: word, tone: availability.tone)
        }
    }
}

// "Legal notices" (D17-UI-PLAN.md section 8, Help and About; step U10; renamed from "Open-source licences" at the
// owner's request, 2026-12-08): the repository's THIRD_PARTY_NOTICES,
// bundled with the app as a resource (apps/ios/project.yml; scripts/build-ios.sh checks it is in the built app and
// equal to the repository's file). Shown as published, in English and left to right in every language, selectable;
// the lead says so. A build without the file says that the list is not in this build, rather than showing nothing.

import SimCompanionShell
import SwiftUI

struct LicencesView: View {
    @State private var paragraphs: [String]? = LicencesView.load()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ShellMetrics.cardGap) {
                Text(shell: .licencesNote)
                    .font(.shell(.subheadline))
                    .foregroundStyle(ShellTheme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let paragraphs {
                    ShellCard {
                        ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                            Text(verbatim: paragraph)
                                .font(.footnote.monospaced())
                                .foregroundStyle(ShellTheme.textPrimary)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .environment(\.layoutDirection, .leftToRight)
                    .textSelection(.enabled)
                } else {
                    ShellReasonLine(reason: .licencesMissing)
                }
            }
            .padding(.horizontal, ShellMetrics.screenMargin)
            .padding(.top, ShellMetrics.grid * 2)
            .padding(.bottom, ShellMetrics.sectionGap)
        }
        .navigationTitle(Text(shell: SettingsPage.licences.title))
    }

    /// The bundled notices, paragraph by paragraph; nil when this build does not carry them.
    nonisolated private static func load() -> [String]? {
        guard let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: nil),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let paragraphs = text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .newlines) }
            .filter { !$0.isEmpty }
        return paragraphs.isEmpty ? nil : paragraphs
    }
}

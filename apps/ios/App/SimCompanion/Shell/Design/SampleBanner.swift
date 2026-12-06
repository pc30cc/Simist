// The sample banner (COPY-RULES.md section 6; `SampleBanner` in SimCompanionShell): "Sample phone · made-up data" with
// Exit, on every tab and sheet of the sample phone and never dismissible there. #1F1400 on #FFC24B (11.3:1). VoiceOver
// reads it as one button: "Sample phone with made-up data. Exit sample phone".

import SwiftUI
import SimCompanionShell

struct SampleBannerView: View {
    let banner: SampleBanner
    let exit: () -> Void

    var body: some View {
        HStack(spacing: ShellMetrics.grid * 3) {
            Label {
                Text(shell: banner.text)
            } icon: {
                Image(systemName: "theatermasks.fill")
            }
            .font(.footnote.weight(.semibold))
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: exit) {
                Text(shell: banner.exit)
                    .font(.footnote.weight(.bold))
                    .padding(.horizontal, ShellMetrics.grid * 3)
                    .frame(minHeight: ShellMetrics.touchMin)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(ShellTheme.sampleBannerText)
        .padding(.horizontal, ShellMetrics.screenMargin)
        .background(ShellTheme.sampleBannerBackground)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(shell: banner.accessibilityLabel))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { exit() }
    }
}

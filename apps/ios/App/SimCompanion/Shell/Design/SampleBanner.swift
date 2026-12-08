// The sample banner (COPY-RULES.md section 6; `SampleBanner` in SimCompanionShell): "Sample phone · made-up data" with
// Exit, on every tab and sheet of the sample phone and never dismissible there. #1F1400 on #FFC24B (11.3:1). VoiceOver
// reads it as one button: "Sample phone with made-up data. Exit sample phone".
//
// Where it is (U11): above the tabs (ShellRootView.swift, `ShellBars`), and at the top of every sheet and cover the
// sample phone can show through `sheetSampleBanner`: the keypad, a new or forwarded message, the guided tour's paged
// sheet (VoiceOver), the tour's spotlight, whose scrim covers the tabs' banner (review HC2-4), and the sample call
// preview. The pair sheet carries it too, although the sample phone never opens
// it. A sheet's Exit closes the sheet, then leaves the sample phone (`ShellModel.sampleExitAsked`). In the live shell
// there is no banner and the modifier draws nothing.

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
            .font(.shell(.footnote, weight: .semibold))
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: exit) {
                Text(shell: banner.exit)
                    .font(.shell(.footnote, weight: .bold))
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

/// The sample banner at the top of a sheet or cover of the sample phone; nothing in the live shell. Exit runs [close]
/// (closes the sheet), then leaves the sample phone.
struct SheetSampleBanner: ViewModifier {
    let model: ShellModel
    let close: () -> Void

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if let banner = model.sampleBanner {
                    SampleBannerView(banner: banner) {
                        close()
                        model.sampleExitAsked = true
                    }
                }
            }
    }
}

extension View {
    /// `SheetSampleBanner`: the sample banner at the top of a sheet of the sample phone.
    func sheetSampleBanner(_ model: ShellModel, close: @escaping () -> Void) -> some View {
        modifier(SheetSampleBanner(model: model, close: close))
    }
}

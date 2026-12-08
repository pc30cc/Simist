// The in-app sample call preview (D17-UI-PLAN.md section 8, "Sample call preview"; COPY-RULES.md sections 5 and 6;
// step U11). Sample phone only, from Settings ("Show a sample call"): a full-screen picture of how a call screen of the
// shell shows an incoming call, with the sample phone's made-up caller (`DemoCallPreview`), under the sample banner.
//
// - In the app only: no CallKit, no ringtone or sound, no audio session (spec §15), no notification. This file and the
//   package type name none of them (scripts/check-shell-ui.sh, class demo); it is not the live call screen
//   (`InCallView`), which the sample phone never mounts.
// - It says what it is first ("A preview with made-up data. Nothing rings, no sound plays and no call is made.") and
//   where a real call's audio is today ("For now you talk on the Android phone.").
// - Decline and Answer do nothing and say so ("Sample phone: no call was made."); Close ends the preview; Exit on its
//   banner ends the preview and leaves the sample phone.
// - Refused while a live call is shown (`ShellModel.openSampleCall`); a live call that starts while it is open leaves
//   the sample phone, and this cover goes with the sample phone's root (`LiveCallRule`, ShellRootView.swift).
// - The caller's number is in its left-to-right isolate and never mirrored; the buttons' order follows the layout
//   direction, and their symbols are semantic.
// - Dark in both appearances, as the iPhone's call screen and the live call screen (`InCallView`) are (D36).

import SimCompanionShell
import SwiftUI

/// The sample call preview on screen. Item-based, so the preview stays drawn while its cover goes.
struct ShownSampleCall: Identifiable {
    let id = UUID()
    let preview: DemoCallPreview
}

/// Presents the sample call preview over the sample phone in a full-screen cover, as a call screen would be. The live
/// shell has none (its own `ShellCallPresenter` is the only call presenter there).
struct SampleCallPresenter: ViewModifier {
    @Bindable var model: ShellModel

    @ViewBuilder func body(content: Content) -> some View {
        if model.mode == .sample {
            content
                .fullScreenCover(item: $model.sampleCall) { shown in
                    SampleCallPreviewView(model: model, preview: shown.preview)
                }
        } else {
            content
        }
    }
}

private struct SampleCallPreviewView: View {
    let model: ShellModel
    let preview: DemoCallPreview
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: ShellMetrics.sectionGap) {
                    ShellCard {
                        Label {
                            Text(shell: preview.note)
                                .foregroundStyle(ShellTheme.textPrimary)
                        } icon: {
                            Image(systemName: "theatermasks.fill")
                                .foregroundStyle(ShellTheme.tone(.info))
                        }
                        .font(.shell(.subheadline))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    SampleCaller(preview: preview)
                    Label {
                        Text(shell: preview.audioNote)
                    } icon: {
                        Image(systemName: "info.circle")
                    }
                    .font(.shell(.footnote))
                    .foregroundStyle(ShellTheme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(alignment: .top, spacing: ShellMetrics.grid * 12) {
                        ForEach(preview.controls, id: \.self) { control in
                            SampleCallButton(control: control) { model.tapSampleCall(control) }
                        }
                    }
                    .padding(.top, ShellMetrics.grid * 4)
                }
                .padding(.horizontal, ShellMetrics.screenMargin)
                .padding(.vertical, ShellMetrics.grid * 4)
                .frame(maxWidth: .infinity)
            }
            .shellScreenBackground()
            .navigationTitle(Text(shell: .sampleCallTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text(shell: .actionClose)
                    }
                }
            }
            .sheetSampleBanner(model) { dismiss() }
            .modifier(ShellNoticeHost(model: model))
        }
        // A picture of a call screen: dark in both appearances, as the iPhone's own call screen is (owner decision
        // D36 keeps it so; scripts/check-shell-ui.sh allows a forced appearance in this file only).
        .preferredColorScheme(.dark)
        .tint(ShellTheme.accent)
    }
}

/// The made-up caller: avatar, name (or number), the number under a name, "Incoming call" and the SIM. Read by
/// VoiceOver as one element.
private struct SampleCaller: View {
    let preview: DemoCallPreview

    var body: some View {
        VStack(spacing: ShellMetrics.grid * 2) {
            ShellAvatar(initials: preview.initials, large: true)
            Text(verbatim: ShellFormat.title(preview.title))
                .font(.shell(.title, weight: .semibold))
                .foregroundStyle(ShellTheme.textPrimary)
                .multilineTextAlignment(.center)
            if let number = preview.number {
                Text(verbatim: number)
                    .font(.shell(.title3))
                    .foregroundStyle(ShellTheme.textSecondary)
                    .environment(\.layoutDirection, .leftToRight)
            }
            Text(shell: preview.state)
                .font(.shell(.headline))
                .foregroundStyle(ShellTheme.textSecondary)
            if let sim = preview.sim {
                Label {
                    Text(verbatim: ShellFormat.sim(sim))
                } icon: {
                    Image(systemName: "simcard")
                }
                .font(.shell(.subheadline))
                .foregroundStyle(ShellTheme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// A round button of the preview with its word under it. White glyph on an icon-tile colour (at least 3:1); the word
/// is primary text on the background.
private struct SampleCallButton: View {
    let control: DemoCallControl
    let action: () -> Void
    @ScaledMetric(relativeTo: .title) private var size = 72.0

    var body: some View {
        Button(action: action) {
            VStack(spacing: ShellMetrics.grid * 2) {
                Image(systemName: control.symbol)
                    .font(.title.weight(.semibold))
                    .foregroundStyle(ShellTheme.tileGlyph)
                    .frame(width: CGFloat(size), height: CGFloat(size))
                    .background(Color(shell: control.tile), in: Circle())
                    .accessibilityHidden(true)
                Text(shell: control.title)
                    .font(.shell(.subheadline, weight: .semibold))
                    .foregroundStyle(ShellTheme.textPrimary)
            }
            .frame(minWidth: ShellMetrics.touchMin, minHeight: ShellMetrics.touchMin)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

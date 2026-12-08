// The keypad sheet (D17-UI-PLAN.md section 8, "Keypad sheet"; `KeypadPresenter` decides the route, the call button
// and its reason).
//
// - The number, the grid and the keys are left to right in every language and never mirrored; the number is in ASCII
//   digits, grouped for reading. Persian and Arabic-Indic digits pasted in are folded (`KeypadPresenter.pasted`).
// - The pill says whether placing calls works now ("In testing" while G2-CONTROL is open, "Sample" on the sample
//   phone, or why not); the permanent note says the call goes out on the Android phone's SIM and that for now you
//   talk on the Android phone.
// - An emergency number never goes to the Android phone: the call button opens this iPhone's own Phone app (`tel:`,
//   iOS asks to confirm), in every mode and link state, and the sheet says so while the number is typed.
// - A service code (`*`, `#`) is never dialled and no USSD code is sent from the shell: the sheet shows why.
// - A number for the Android phone is placed once the sheet has gone (`ShellModel.pendingCall`): the call screen is a
//   full-screen cover on the shell's root. The sample phone's call does nothing and says so, in the sheet.
// - Touch and hold 0 for +; touch and hold Delete to clear. The SIM chooser when there is more than one SIM.
// - The keys grow with the text size, but never past the sheet's width: three keys and their gaps always fit, with
//   smaller gaps at the accessibility sizes (`KeypadPresenter.keySize`, U9 review R7).
// - Drawn as the iPhone's own keypad (owner decision D36), light or dark with the iPhone: the number large at the top,
//   round grey keys with their digit and the letters under it, the green call button, and Delete once something is
//   typed (`KeypadState.showsDelete`), on the system background. The keys do not light up while touched; each key
//   gives the system's selection haptic instead.

import Observation
import SimCompanionShell
import SwiftUI

/// What is typed on the keypad. A class, so the system's paste control can hand text to it from its own callback.
@MainActor
@Observable
final class ShellKeypadInput {
    var typed = ""
}

struct ShellKeypadSheet: View {
    let model: ShellModel
    @State private var input = ShellKeypadInput()
    @State private var sim: Data?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .largeTitle) private var scaledKey = ShellTokens.Size.keypadKey
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The width the keys share (the sheet's width less its margins); 0 until measured.
    @State private var contentWidth: CGFloat = 0

    /// The gap between two keys of a row, smaller at the accessibility text sizes.
    private var keyGap: CGFloat { typeSize.isAccessibilitySize ? ShellMetrics.grid * 3 : ShellMetrics.grid * 6 }

    /// A key's diameter: scaled with the text size, capped to the width (U9 review R7).
    private var keySize: CGFloat {
        CGFloat(KeypadPresenter.keySize(scaled: Double(scaledKey), width: Double(contentWidth), gap: Double(keyGap)))
    }

    var body: some View {
        let context = model.listContext
        let state = KeypadPresenter.state(input.typed, context: context)
        NavigationStack {
            ScrollView {
                VStack(spacing: ShellMetrics.grid * 4) {
                    if let pill = state.placeCalls.pill {
                        StatusPill(word: pill, tone: state.placeCalls.tone)
                    }
                    numberField(state)
                    if let message = state.emergencyMessage {
                        Label {
                            Text(shell: message)
                                .foregroundStyle(ShellTheme.toneText(.warning))
                        } icon: {
                            Image(systemName: "phone.badge.waveform")
                                .foregroundStyle(ShellTheme.tone(.warning))
                        }
                        .font(.shell(.subheadline, weight: .semibold))
                        .multilineTextAlignment(.center)
                    } else if case .unavailable(let reason?) = state.callButton {
                        ShellReasonLine(reason: reason)
                    }
                    if case .call = state.route {
                        ShellSimChooser(sims: model.source.deviceStatus?.sims ?? [], selection: $sim)
                    }
                    ShellKeypadGrid(input: input, keySize: keySize, gap: keyGap)
                        .padding(.top, ShellMetrics.grid * 2)
                    controls(state)
                    Label {
                        Text(shell: .whatWorksCallsNote)
                    } icon: {
                        Image(systemName: "phone.connection")
                    }
                    .font(.shell(.footnote))
                    .foregroundStyle(ShellTheme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, ShellMetrics.screenMargin)
                .padding(.vertical, ShellMetrics.grid * 3)
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                contentWidth = max(0, width - 2 * ShellMetrics.screenMargin)
            }
            // The sheet's own system background (no screen background drawn over it).
            .navigationTitle(Text(shell: .keypadOpen))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text(shell: .actionClose)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    pasteButton()
                }
            }
            // Exit leaves the sample phone, and with it this sheet.
            .sheetSampleBanner(model) { dismiss() }
            .modifier(ShellNoticeHost(model: model))
        }
        .tint(ShellTheme.accent)
        .sensoryFeedback(.selection, trigger: input.typed)
    }

    /// The system's paste control: no paste prompt, and its label comes from the system. Pasted text is folded to the
    /// keypad's characters (`KeypadPresenter.pasted`).
    private func pasteButton() -> some View {
        let input = self.input
        return PasteButton(payloadType: String.self) { strings in
            let text = strings.first ?? ""
            Task { @MainActor in input.typed = KeypadPresenter.pasted(text) }
        }
        .labelStyle(.iconOnly)
    }

    /// The typed number, left to right, with the contact's name when it is one.
    private func numberField(_ state: KeypadState) -> some View {
        VStack(spacing: ShellMetrics.grid) {
            Text(verbatim: state.display)
                .font(.largeTitle.weight(.regular).monospacedDigit())
                .foregroundStyle(ShellTheme.textPrimary)
                .minimumScaleFactor(0.5)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: ShellMetrics.buttonMinHeight)
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityAddTraits(.updatesFrequently)
            if let name = state.name {
                Text(verbatim: name)
                    .font(.shell(.headline))
                    .foregroundStyle(ShellTheme.textSecondary)
            }
        }
    }

    /// The call button between an empty space and Delete, as on the iPhone's keypad, in the keys' three columns; left
    /// to right.
    private func controls(_ state: KeypadState) -> some View {
        HStack(spacing: keyGap) {
            Color.clear
                .frame(width: keySize, height: keySize)
                .accessibilityHidden(true)
            Button {
                callTapped(state)
            } label: {
                Image(systemName: "phone.fill")
                    .font(.title.weight(.semibold))
                    .foregroundStyle(state.callButton.isAvailable ? ShellTheme.glyphOnColour : ShellTheme.textSecondary)
                    .frame(width: keySize, height: keySize)
                    .background(state.callButton.isAvailable ? ShellTheme.callButton : ShellTheme.buttonDisabled,
                                in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!state.callButton.isAvailable)
            .accessibilityLabel(Text(shell: .actionCall))
            Button {
                input.typed = KeypadPresenter.deleteLast(input.typed)
            } label: {
                Image(systemName: "delete.backward")
                    .font(.title2)
                    .foregroundStyle(ShellTheme.textSecondary)
                    .frame(width: keySize, height: keySize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.6).onEnded { _ in input.typed = "" })
            .opacity(state.showsDelete ? 1 : 0)
            .disabled(!state.showsDelete)
            .accessibilityLabel(Text(shell: .keypadDelete))
            .accessibilityHidden(!state.showsDelete)
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    private func callTapped(_ state: KeypadState) {
        switch state.route {
        case .emergency(let url):
            // This iPhone's own Phone app; iOS asks to confirm. The sheet's message stays.
            if let url = URL(string: url) { openURL(url) }
        case .call(let number):
            if model.source.isSample {
                model.show(model.source.call(number, sim: sim))
            } else {
                model.pendingCall = PendingCall(number: number, sim: sim)
                dismiss()
            }
        case .empty, .serviceCode, .invalid:
            break
        }
    }
}

/// The twelve keys in their fixed order, never mirrored.
private struct ShellKeypadGrid: View {
    let input: ShellKeypadInput
    let keySize: CGFloat
    let gap: CGFloat

    var body: some View {
        Grid(horizontalSpacing: gap, verticalSpacing: ShellMetrics.grid * 4) {
            ForEach(KeypadPresenter.keys, id: \.self) { row in
                GridRow {
                    ForEach(row, id: \.self) { key in
                        ShellKeypadKey(key: key, size: keySize) { character in
                            input.typed = KeypadPresenter.append(input.typed, character)
                        }
                    }
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// One key: its digit and the letters under it. 0 types + when touched and held.
private struct ShellKeypadKey: View {
    let key: KeypadKey
    /// The diameter (`ShellKeypadSheet.keySize`).
    let size: CGFloat
    let press: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Text(verbatim: key.digit)
                .font(.largeTitle.weight(.regular))
                .minimumScaleFactor(0.5)
            if !key.letters.isEmpty {
                Text(verbatim: key.letters)
                    .font(.caption2.weight(.bold))
                    .tracking(1.5)
                    .minimumScaleFactor(0.5)
            }
        }
        .foregroundStyle(ShellTheme.textPrimary)
        .frame(width: size, height: size)
        .background(ShellTheme.keypadKey, in: Circle())
        .contentShape(Circle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: key.digit))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { press(key.digit) }
        .onTapGesture { press(key.digit) }
        .modifier(ShellZeroKeyHold(isZero: key.digit == KeypadPresenter.zeroKey, typePlus: { press(KeypadPresenter.plus) }))
    }
}

/// The 0 key: touch and hold types +; its hint says so, and VoiceOver has the same as an action.
private struct ShellZeroKeyHold: ViewModifier {
    let isZero: Bool
    let typePlus: () -> Void

    @ViewBuilder func body(content: Content) -> some View {
        if isZero {
            content
                .onLongPressGesture(minimumDuration: 0.5, perform: typePlus)
                .accessibilityHint(Text(shell: .keypadZeroHint))
                .accessibilityAction(named: Text(shell: .keypadZeroHint), typePlus)
        } else {
            content
        }
    }
}

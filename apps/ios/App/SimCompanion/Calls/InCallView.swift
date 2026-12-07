import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import SwiftUI

/// Full-screen call view (WS-I), laid out after Tether 1.3.3's InCallView (MIT, d1f97d3 = 2tell-old b5998b5): caller and
/// status on top, round controls, Decline / Accept while ringing, the red end button below, a keypad for tones, and a
/// chevron that hides it (a banner brings it back). Actions on a call CallKit shows go through CallKit. Controls the
/// protocol does not carry (speaker, mute, audio route, add call) are not shown: the call's audio stays on the Android
/// phone in this build (G2-MEDIA open, WS-A). Digits are never logged.
struct InCallView: View {
    let phone: PhoneCenter
    @State private var keypad = false
    @State private var typed = ""

    var body: some View {
        let _ = phone.version
        let call = phone.screenCall.flatMap { phone.commands.calls[$0] }
        ZStack {
            LinearGradient(colors: [Color(red: 0.05, green: 0.22, blue: 0.21), .black], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                header(call)
                    .padding(.top, 24)
                Spacer()
                if let call {
                    let offered = Set(call.supportedActions)
                    if keypad && offered.contains(.dtmf) {
                        KeypadPad(typed: $typed) { d in phone.act(.dtmf(String(d)), callRef: call.callRef) }
                    } else if call.status == .ringingIn {
                        incoming(call, offered)
                    } else {
                        controls(call, offered)
                    }
                }
                Spacer()
                bottom(call)
                    .padding(.bottom, 40)
            }
            .padding(.horizontal, 32)
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .onChange(of: phone.screenCall) { _, _ in keypad = false; typed = "" }
    }

    private func header(_ call: SCv1_CallState?) -> some View {
        VStack(spacing: 8) {
            HStack {
                Button { phone.showCallScreen = false } label: {
                    Image(systemName: "chevron.down").font(.system(size: 18, weight: .semibold))
                        .frame(width: 36, height: 36).background(.white.opacity(0.12), in: Circle())
                }
                .accessibilityLabel(Text("calls.hide_screen"))
                Spacer()
                if let call, let sim = phone.simName(call.simRef) {
                    Label { Text(verbatim: sim) } icon: { Image(systemName: "simcard") }
                        .font(.footnote.weight(.medium)).opacity(0.7)
                }
            }
            if keypad && !typed.isEmpty {
                Text(verbatim: typed).font(.system(size: 34, weight: .light)).lineLimit(1).minimumScaleFactor(0.5)
                    .environment(\.layoutDirection, .leftToRight)
            } else {
                Text(verbatim: call.map { phone.displayName($0.number, presentation: $0.presentation) }
                     ?? phone.dialingNumber.map { phone.displayName($0) } ?? "")
                    .font(.system(size: 34)).lineLimit(1).minimumScaleFactor(0.5)
            }
            CallStatusText(call: call, dialling: phone.dialingNumber != nil)
                .font(.system(size: 17)).opacity(0.75)
            Text("calls.audio_on_android").font(.footnote).opacity(0.6).multilineTextAlignment(.center)
            if let issue = phone.lastIssue {
                Text(verbatim: issue.text(phone.language)).font(.footnote).foregroundStyle(.yellow)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func controls(_ call: SCv1_CallState, _ offered: Set<SCv1_CallAction>) -> some View {
        let held = call.status == .held
        return HStack(spacing: 26) {
            RoundControl(icon: held ? "pause.fill" : "pause", label: "calls.action.hold", on: held) {
                phone.act(.setHeld(!held), callRef: call.callRef)
            }
            .disabled(!(held ? offered.contains(.unhold) : offered.contains(.hold)))
            RoundControl(icon: "circle.grid.3x3.fill", label: "calls.action.keypad", on: false) { keypad = true }
                .disabled(!offered.contains(.dtmf))
        }
    }

    private func incoming(_ call: SCv1_CallState, _ offered: Set<SCv1_CallAction>) -> some View {
        HStack {
            VStack(spacing: 10) {
                CallButton(color: .red, icon: "phone.down.fill") { phone.act(.end, callRef: call.callRef) }
                    .disabled(!offered.contains(.reject) && !offered.contains(.end))
                Text("calls.action.reject").font(.footnote)
            }
            Spacer()
            VStack(spacing: 10) {
                CallButton(color: .green, icon: "phone.fill") { phone.act(.answer, callRef: call.callRef) }
                    .disabled(!offered.contains(.answer))
                Text("calls.action.answer").font(.footnote)
            }
        }
        .padding(.horizontal, 12)
    }

    @ViewBuilder private func bottom(_ call: SCv1_CallState?) -> some View {
        if let call {
            if call.status != .ringingIn {
                ZStack {
                    CallButton(color: .red, icon: "phone.down.fill") { phone.act(.end, callRef: call.callRef) }
                        .disabled(!call.supportedActions.contains(.end) && !call.supportedActions.contains(.reject))
                    if keypad {
                        HStack {
                            Spacer()
                            Button("calls.keypad.hide") { keypad = false }.padding(.trailing, 8)
                        }
                    }
                }
            }
        } else if phone.dialingNumber != nil {
            CallButton(color: .red, icon: "phone.down.fill") { phone.cancelDialling() }
        }
    }
}

/// "calling…", "00:42", "On hold", "Call ended", ticking once a second.
struct CallStatusText: View {
    let call: SCv1_CallState?
    let dialling: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            Text(verbatim: status(at: ctx.date)).monospacedDigit()
        }
    }

    private func status(at now: Date) -> String {
        guard let call else { return dialling ? String(localized: "calls.status.calling") : String(localized: "calls.status.ended") }
        switch call.status {
        case .active:
            if call.connectedMs > 0 {
                let since = Date(timeIntervalSince1970: TimeInterval(call.connectedMs) / 1000)
                return Duration.seconds(max(0, Int(now.timeIntervalSince(since)))).formatted(.time(pattern: .minuteSecond))
            }
            return String(localized: "calls.status.active")
        default:
            return NSLocalizedString(CallLabels.statusKey(call.status), comment: "")
        }
    }
}

struct RoundControl: View {
    let icon: String
    let label: LocalizedStringKey
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 26))
                    .frame(width: 72, height: 72)
                    .background(on ? Color.white : Color.white.opacity(0.15), in: Circle())
                    .foregroundStyle(on ? Color.black : Color.white)
                Text(label).font(.footnote)
            }
        }
        .buttonStyle(.plain)
    }
}

struct CallButton: View {
    let color: Color
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 30)).foregroundStyle(.white)
                .frame(width: 76, height: 76).background(color, in: Circle())
        }
        .buttonStyle(.plain)
    }
}

/// Tones during a call: one command per key; always laid out left to right.
struct KeypadPad: View {
    @Binding var typed: String
    let press: (Character) -> Void
    private let keys: [Character] = Array("123456789*0#")

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(80)), count: 3), spacing: 14) {
            ForEach(keys, id: \.self) { k in
                Button {
                    typed.append(k)
                    press(k)
                } label: {
                    Text(verbatim: String(k)).font(.system(size: 30, weight: .regular, design: .rounded))
                        .frame(width: 72, height: 72).background(Color.white.opacity(0.15), in: Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// Presents the call screen over the app while a call is shown, and a "return to call" banner when it is hidden
/// (Tether's ReturnToCallBanner). Applied once at the root of the session screens.
struct CallScreenPresenter: ViewModifier {
    let phone: PhoneCenter

    func body(content: Content) -> some View {
        let _ = phone.version
        let live = phone.screenCall != nil || phone.dialingNumber != nil
        content
            .safeAreaInset(edge: .top) {
                if live && !phone.showCallScreen {
                    Button { phone.showCallScreen = true } label: {
                        Text("calls.return_to_call").font(.footnote.weight(.semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                            .background(Color.green).foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
            }
            .fullScreenCover(isPresented: Binding(get: { phone.showCallScreen && live }, set: { phone.showCallScreen = $0 })) {
                // NF-2: a tapped notice closes it (nothing typed here; the call goes on, its banner brings it back).
                InCallView(phone: phone).heldInput(phone, holds: false, close: { phone.showCallScreen = false })
            }
            // D22: a call started from the Phone app's Recents or a contact card names the Android SIM before dialling.
            // The number comes with the dialog (`presenting:`): SwiftUI clears the binding, so `phoneAppCall`, before a
            // button's action runs (review of D22, finding 3).
            .confirmationDialog(Text("calls.intent.title \(phone.phoneAppCall.map { phone.displayName($0) } ?? "")"),
                                isPresented: Binding(get: { phone.phoneAppCall != nil },
                                                     set: { if !$0 { phone.cancelPhoneAppCall() } }),
                                titleVisibility: .visible, presenting: phone.phoneAppCall) { number in
                ForEach(Array(phone.sims.enumerated()), id: \.offset) { i, sim in
                    Button(String(localized: "calls.intent.call_with \(CallLabels.simName(sim, index: i))")) {
                        phone.confirmPhoneAppCall(number, sim: sim.simRef)
                    }
                }
                Button("calls.intent.cancel", role: .cancel) { phone.cancelPhoneAppCall() }
            } message: { _ in
                Text(LocalizedStringKey(phone.commands.connected ? "calls.intent.message" : "calls.not_connected"))
            }
    }
}

import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import SwiftUI

/// Development-quality in-call screen (WS-I): the gateway's state of one call and the actions it offers now. Actions on
/// a call CallKit shows go through CallKit, so both screens stay in step. DTMF: one command per key; digits are never
/// logged. The call's audio stays on the Android phone in this build (G2-MEDIA open).
struct InCallView: View {
    let phone: PhoneCenter
    let callRef: Data
    @State private var keypad = false

    var body: some View {
        let _ = phone.version
        List {
            if let call = phone.commands.calls[callRef] {
                let offered = Set(call.supportedActions)
                Section {
                    Text(verbatim: CallLabels.party(number: call.number, presentation: call.presentation)).font(.title2)
                    Text(LocalizedStringKey(CallLabels.statusKey(call.status)))
                    if call.connectedMs > 0, call.status == .active || call.status == .held {
                        Text(Date(timeIntervalSince1970: TimeInterval(call.connectedMs) / 1000), style: .timer)
                            .monospacedDigit()
                    }
                    Text("calls.audio_on_android").font(.footnote)
                }
                Section {
                    if offered.contains(.answer) {
                        Button("calls.action.answer") { phone.act(.answer, callRef: callRef) }
                    }
                    if offered.contains(.hold) {
                        Button("calls.action.hold") { phone.act(.setHeld(true), callRef: callRef) }
                    }
                    if offered.contains(.unhold) {
                        Button("calls.action.unhold") { phone.act(.setHeld(false), callRef: callRef) }
                    }
                    if offered.contains(.dtmf) {
                        Toggle("calls.action.keypad", isOn: $keypad)
                    }
                    if offered.contains(.end) || offered.contains(.reject) {
                        Button(LocalizedStringKey(offered.contains(.answer) ? "calls.action.reject" : "calls.action.end"), role: .destructive) {
                            phone.act(.end, callRef: callRef)
                        }
                    }
                    if offered.isEmpty {
                        Text("calls.no_actions").font(.footnote)
                    }
                }
                if keypad && offered.contains(.dtmf) {
                    Section("calls.action.keypad") {
                        Keypad { digit in phone.act(.dtmf(String(digit)), callRef: callRef) }
                    }
                }
            } else {
                Section { Text("calls.status.ended") }
            }
            if let issue = phone.lastIssue {
                Section { Text(verbatim: issue.text(phone.language)).font(.footnote) }
            }
        }
        .navigationTitle(Text("calls.incall.title"))
    }
}

/// A telephone keypad; always laid out left to right (as on phones in Persian too).
struct Keypad: View {
    let press: (Character) -> Void
    private let keys: [Character] = Array("123456789*0#")

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 12) {
            ForEach(keys, id: \.self) { k in
                Button { press(k) } label: {
                    Text(verbatim: String(k)).font(.title2.monospacedDigit()).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

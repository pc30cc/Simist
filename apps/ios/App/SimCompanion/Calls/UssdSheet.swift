import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import SwiftUI

/// The carrier-code (USSD) conversation (WS-I), after Tether 1.3.3's UssdSheet (MIT, d1f97d3 = 2tell-old b5998b5): the
/// code this iPhone sent, the network's answer (a Persian answer lays out right to left), a spinner while waiting.
/// One code per tap through the gateway's `sendUssdRequest` (`ussd_request`); never resent (a code may buy a package).
/// Not taken: Tether's reply field for an open carrier menu (protocol 1.1 has one request and one answer only).
/// Codes and answers are shown here only, never logged.
struct UssdSheet: View {
    let phone: PhoneCenter
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var sim: Data?

    var body: some View {
        let _ = phone.version
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("calls.ussd.notice").font(.footnote).foregroundStyle(.secondary)
                        ForEach(phone.ussdLines) { line in
                            HStack {
                                if line.fromMe { Spacer(minLength: 60) }
                                Text(verbatim: line.text)
                                    .font(line.fromMe ? .body.monospaced() : .body)
                                    .foregroundStyle(line.failed ? Color.red : line.fromMe ? Color.white : Color.primary)
                                    .multilineTextAlignment(.leading)
                                    .textSelection(.enabled)
                                    .padding(.horizontal, 13).padding(.vertical, 8)
                                    .background(line.fromMe ? Color.green : Color(.systemGray5),
                                                in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                                    .environment(\.layoutDirection, line.rightToLeft ? .rightToLeft : .leftToRight)
                                if !line.fromMe { Spacer(minLength: 40) }
                            }
                            .id(line.id)
                        }
                        if phone.ussdPending {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("calls.ussd.waiting").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding()
                }
                .onChange(of: phone.ussdLines.last?.id) { _, _ in // the count stops at `maxUssdLines`
                    if let last = phone.ussdLines.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 6) {
                    SimPicker(sims: phone.sims, selection: $sim)
                    HStack(spacing: 8) {
                        TextField("calls.ussd.code", text: $code)
                            .keyboardType(.phonePad)
                            .font(.body.monospaced())
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .background(Color(.secondarySystemBackground), in: Capsule())
                            .environment(\.layoutDirection, .leftToRight)
                        Button {
                            phone.sendUssd(code, sim: sim)
                            code = ""
                        } label: {
                            Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                                .accessibilityLabel(Text("calls.ussd.send"))
                        }
                        .disabled(!isCode || phone.ussdPending || !phone.commands.connected || !phone.serves(.ussd))
                    }
                }
                .padding(.horizontal).padding(.vertical, 8)
                .background(.bar)
            }
            .navigationTitle(Text("calls.ussd.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("calls.close") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        // NF-2: a tapped notice closes it only while no code is typed (its lines stay in `PhoneCenter`).
        .heldInput(phone, holds: !code.isEmpty, close: { dismiss() })
    }

    private var isCode: Bool {
        if case .serviceCode = NumberShape.of(code) { return true }
        return false
    }
}

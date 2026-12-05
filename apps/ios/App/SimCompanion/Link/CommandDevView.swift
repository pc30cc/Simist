import Darwin
import SimCompanionCommands
import SimCompanionProtocol
import SwiftUI

/// DEVELOPMENT SCREEN (WS-C): one SMS to a typed number, place / answer / reject / end / hold a call, DTMF, and the
/// gateway's status — to drive SIM-CONTROL-1 on the phones. Not the product UI (that waits for D17). Nothing here logs
/// a number, a message text or a digit; operations are shown by kind, state and reason only.
struct CommandDevView: View {
    let model: LinkSessionModel
    @State private var number = ""
    @State private var text = ""
    @State private var lastIssue: CommandIssue?

    private var client: CommandClient { model.commands }
    private var language: CommandLanguage { Locale.current.language.languageCode?.identifier == "fa" ? .fa : .en }

    var body: some View {
        let _ = model.commandsVersion // redraw when the client's model changes
        List {
            Section { Text("commands.dev.notice").font(.callout) }
            Section("commands.dev.status") {
                LabeledContent("commands.dev.connected", value: client.connected ? "✓" : "–")
                let s = client.deviceStatus
                LabeledContent("commands.dev.sims", value: "\(s?.sims.count ?? 0)")
                LabeledContent("commands.dev.features", value: "\(s?.features.count ?? 0)")
                Button("commands.dev.refresh") { client.requestStatus() }
            }
            Section("commands.dev.sms") {
                TextField("commands.dev.number", text: $number).keyboardType(.phonePad)
                TextField("commands.dev.text", text: $text, axis: .vertical)
                Button("commands.dev.send_sms") { run { client.sendSms(simRef: sim, to: number, body: text) } }
                Button("commands.dev.dial") { run { client.dial(simRef: sim, number: number) } }
            }
            #if DEBUG
            // SIM-CONTROL-1 X1/X2 only: deliberately repeat the newest operation with the same id (the gateway must not
            // execute it twice) and send an SMS command stamped at the session start (the gateway must refuse it).
            Section("commands.dev.gateway_tests") {
                Button("commands.dev.test_duplicate") {
                    if let id = client.order.last { client.debugResendSameOperation(id) }
                }
                Button("commands.dev.test_stale") { run { client.debugStaleSms(simRef: sim, to: number, body: text) } }
            }
            // ADR-0009 background run (lk1-background-run.sh, state "process ended from a debug button"): ends this
            // process at once, as a crash would, so the run can observe TN3115's "App crashed" row. Debug builds only,
            // only when a person taps it, never automatic. Not a system memory termination.
            Section {
                Button(role: .destructive) {
                    model.note("LK1 process ended by the debug button (stands for TN3115 'App crashed')")
                    kill(getpid(), SIGKILL)
                } label: {
                    Text(verbatim: "End the process (debug: stands for TN3115 'App crashed')")
                }
            }
            #endif
            Section("commands.dev.calls") {
                ForEach(Array(client.calls.keys).sorted(by: { $0.lexicographicallyPrecedes($1) }), id: \.self) { ref in
                    CallRow(call: client.calls[ref]!, act: { action in run { perform(action, ref) } })
                }
            }
            if let lastIssue {
                Section { Text(verbatim: lastIssue.text(language)).font(.footnote) }
            }
            Section("commands.dev.operations") {
                ForEach(client.order.reversed(), id: \.self) { id in
                    if let op = client.operations[id] {
                        VStack(alignment: .leading) {
                            Text(verbatim: "\(op.kind.rawValue): \(phase(op.phase))")
                            if let i = op.phase.issue { Text(verbatim: i.text(language)).font(.caption) }
                            if op.duplicate { Text("commands.dev.duplicate").font(.caption) }
                        }
                    }
                }
            }
        }
        .navigationTitle(Text("commands.dev.title"))
    }

    /// The SIM the gateway reports as default for SMS, else its first SIM.
    private var sim: Data {
        let sims = client.deviceStatus?.sims ?? []
        return (sims.first(where: { $0.defaultForSms }) ?? sims.first)?.simRef ?? Data()
    }

    private func perform(_ action: SCv1_CallAction, _ ref: Data) -> Result<Data, CommandIssue> {
        switch action {
        case .answer: return client.answer(callRef: ref)
        case .reject: return client.reject(callRef: ref)
        case .end: return client.end(callRef: ref)
        case .hold: return client.hold(callRef: ref)
        case .unhold: return client.unhold(callRef: ref)
        default: return client.dtmf(callRef: ref, digit: "1")
        }
    }

    private func run(_ f: () -> Result<Data, CommandIssue>) {
        if case .failure(let i) = f() { lastIssue = i } else { lastIssue = nil }
    }

    private func phase(_ p: OperationPhase) -> String {
        switch p {
        case .sending: return "sending"
        case .accepted: return "accepted"
        case .submitted: return "submitted"
        case .sentReported: return "sent (reported)"
        case .deliveryReported: return "delivered (reported)"
        case .completed: return "completed"
        case .failed: return "failed"
        case .refused: return "refused"
        case .outcomeUnknown: return "outcome unknown"
        case .noAnswer: return "no answer"
        case .notSent: return "not sent"
        }
    }
}

private struct CallRow: View {
    let call: SCv1_CallState
    let act: (SCv1_CallAction) -> Void

    var body: some View {
        VStack(alignment: .leading) {
            Text(verbatim: "\(call.direction) \(call.status)")
            HStack {
                ForEach(call.supportedActions.filter { $0 != .dtmf }, id: \.rawValue) { a in
                    Button(String(describing: a)) { act(a) }.buttonStyle(.bordered)
                }
                if call.supportedActions.contains(.dtmf) {
                    Button("DTMF 1") { act(.dtmf) }.buttonStyle(.bordered)
                }
            }
        }
    }
}

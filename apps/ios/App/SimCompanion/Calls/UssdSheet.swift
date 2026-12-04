import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import SwiftUI

/// USSD request (WS-I): one code per tap through the gateway's `sendUssdRequest` (`ussd_request`), its answer and how
/// the session ended. Never resent by the app (a code may buy a package); interactive menus are not supported.
/// The code and the network's answer are shown here only, never logged.
struct UssdSheet: View {
    let phone: PhoneCenter
    let sim: Data?
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var operation: Data?

    var body: some View {
        let _ = phone.version
        NavigationStack {
            List {
                Section { Text("calls.ussd.notice").font(.footnote) }
                Section {
                    TextField("calls.ussd.code", text: $code)
                        .keyboardType(.phonePad)
                        .environment(\.layoutDirection, .leftToRight)
                    Button("calls.ussd.send") { operation = phone.ussd(code, sim: sim) }
                        .disabled({ if case .serviceCode = NumberShape.of(code) { return false } else { return true } }())
                }
                if let id = operation, let op = phone.commands.operations[id] {
                    Section("calls.ussd.answer") {
                        if let text = op.ussdText {
                            Text(verbatim: text).textSelection(.enabled)
                        } else if op.phase.isFinal || op.ussdEnded != nil {
                            Text("calls.ussd.no_answer")
                        } else {
                            Text("calls.ussd.waiting")
                        }
                        if let issue = op.phase.issue {
                            Text(verbatim: issue.text(phone.language)).font(.footnote)
                        }
                        if op.ussdEnded != nil {
                            Text("calls.ussd.ended").font(.footnote)
                        }
                    }
                }
                if let issue = phone.lastIssue, operation == nil {
                    Section { Text(verbatim: issue.text(phone.language)).font(.footnote) }
                }
            }
            .navigationTitle(Text("calls.ussd.title"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("calls.close") { dismiss() } }
            }
        }
    }
}

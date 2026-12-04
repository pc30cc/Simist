import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import SwiftUI

/// Development-quality phone screen (WS-I; the final design waits for D17): dialer, the gateway's live calls, missed
/// calls and the call log, and the USSD sheet. Numbers are shown, never logged.
struct PhoneView: View {
    let phone: PhoneCenter
    @State private var typed = ""
    @State private var sim: Data?
    @State private var ussdOpen = false

    private var canDial: Bool {
        if case .dialable = NumberShape.of(typed) { return true }
        return false
    }

    var body: some View {
        let _ = phone.version // redraw when the client or the store changed
        let calls = phone.commands.calls.values.sorted { $0.callRef.lexicographicallyPrecedes($1.callRef) }
        List {
            Section { Text("calls.notice").font(.footnote) }
            if !phone.commands.connected {
                Section { Text("calls.not_connected") }
            }
            Section("calls.dialer") {
                TextField("calls.number", text: $typed)
                    .keyboardType(.phonePad)
                    .environment(\.layoutDirection, .leftToRight)
                SimPicker(sims: phone.sims, selection: $sim)
                HStack {
                    Button("calls.call") { phone.dial(typed, sim: sim) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canDial)
                    Spacer()
                    Button("calls.ussd.open") { ussdOpen = true }
                        .buttonStyle(.bordered)
                        .disabled(!phone.serves(.ussd))
                }
            }
            if let issue = phone.lastIssue {
                Section { Text(verbatim: issue.text(phone.language)).font(.footnote) }
            }
            if !calls.isEmpty {
                Section("calls.live") {
                    ForEach(calls, id: \.callRef) { c in
                        NavigationLink {
                            InCallView(phone: phone, callRef: c.callRef)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(verbatim: CallLabels.party(number: c.number, presentation: c.presentation))
                                Text(LocalizedStringKey(CallLabels.statusKey(c.status))).font(.caption)
                            }
                        }
                    }
                }
            }
            if !phone.store.missedCalls.isEmpty {
                Section("calls.missed") {
                    ForEach(Array(phone.store.missedCalls.reversed().enumerated()), id: \.offset) { _, m in
                        HStack {
                            Text(verbatim: CallLabels.party(number: m.number, presentation: m.presentation))
                            Spacer()
                            Text(verbatim: CallLabels.time(m.startedMs)).font(.caption)
                        }
                    }
                }
            }
            Section("calls.recents") {
                if phone.store.recents.isEmpty {
                    Text("calls.recents.empty").font(.footnote)
                }
                ForEach(phone.store.recents, id: \.id) { entry in
                    Button {
                        if entry.presentation == .allowed { typed = entry.number }
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(verbatim: CallLabels.party(number: entry.number, presentation: entry.presentation))
                                Text(LocalizedStringKey(CallLabels.logTypeKey(entry.type))).font(.caption)
                            }
                            Spacer()
                            Text(verbatim: CallLabels.time(entry.startedMs)).font(.caption)
                        }
                    }
                    .buttonStyle(.plain)
                }
                if phone.reachedHistoryCap(.callLog) {
                    Button("calls.recents.more") { phone.loadMore(.callLog) }
                }
            }
        }
        .navigationTitle(Text("calls.title"))
        .sheet(isPresented: $ussdOpen) { UssdSheet(phone: phone, sim: sim) }
        .onAppear { phone.screenOpened() }
    }
}

/// The SIM for a call or a message, when the Android phone has more than one.
struct SimPicker: View {
    let sims: [SCv1_SimStatus]
    @Binding var selection: Data?

    var body: some View {
        if sims.count > 1 {
            Picker("calls.sim", selection: $selection) {
                Text("calls.sim.default").tag(Data?.none)
                ForEach(Array(sims.enumerated()), id: \.offset) { i, s in
                    Text(verbatim: CallLabels.simName(s, index: i)).tag(Data?.some(s.simRef))
                }
            }
        }
    }
}

/// Labels shared by the phone and in-call screens.
enum CallLabels {
    static func party(number: String, presentation: SCv1_NumberPresentation) -> String {
        if presentation == .allowed && !number.isEmpty { return PhoneFormat.display(number) }
        return presentation == .restricted ? String(localized: "calls.withheld_number") : String(localized: "calls.unknown_number")
    }

    static func statusKey(_ s: SCv1_CallStatus) -> String {
        switch s {
        case .dialing: return "calls.status.dialing"
        case .ringingIn: return "calls.status.ringing_in"
        case .ringingOut: return "calls.status.ringing_out"
        case .connecting: return "calls.status.connecting"
        case .active: return "calls.status.active"
        case .held: return "calls.status.held"
        case .ending: return "calls.status.ending"
        case .ended: return "calls.status.ended"
        default: return "calls.status.unknown"
        }
    }

    static func logTypeKey(_ t: SCv1_CallLogType) -> String {
        switch t {
        case .incoming: return "calls.log.incoming"
        case .outgoing: return "calls.log.outgoing"
        case .missed: return "calls.log.missed"
        case .rejected: return "calls.log.rejected"
        case .blocked: return "calls.log.blocked"
        default: return "calls.log.other"
        }
    }

    static func simName(_ s: SCv1_SimStatus, index: Int) -> String {
        if !s.userLabel.isEmpty { return s.userLabel }
        if !s.carrierName.isEmpty { return s.carrierName }
        return "SIM \(s.hasSlotIndex ? Int(s.slotIndex) + 1 : index + 1)"
    }

    static func time(_ ms: UInt64) -> String {
        guard ms > 0 else { return "" }
        return Date(timeIntervalSince1970: TimeInterval(ms) / 1000).formatted(date: .abbreviated, time: .shortened)
    }
}

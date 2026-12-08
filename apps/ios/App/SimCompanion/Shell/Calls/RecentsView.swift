// Calls: Recents (D17-UI-PLAN.md section 8; `RecentsPresenter` decides every row, action and empty state). The Android
// phone's call log as this iPhone holds it, newest first, with All / Missed and search. Drawn as the iPhone's own Phone
// app draws its recents (owner decision D36), with the system's list, navigation bar and colours, light or dark:
//
// - A large title, the All / Missed segmented control in the navigation bar, search under the title, a plain list.
// - A row: a small symbol before an outgoing call only (`RecentRow.directionSymbol`), the name or number (in the system
//   red for a missed or declined call), under it the kind's word and the SIM when the Android phone has more than one,
//   at the trailing edge the time (today's time, "Yesterday", the weekday, else the date: `ListTimeStyle`) and the info
//   button. The kind's word is on every row, so a missed call is never colour alone.
// - A tap calls back while calling back is offered (`RecentTap.call`), as on the iPhone; otherwise it opens the
//   number's details, where the reason is. The info button opens the details (the contact's, when the number is a
//   contact's): Call, Message and Copy, with the reason for any that is not offered. The context menu offers Call and
//   Message when they are offered, and Copy number. A withheld or unknown caller has nothing to call back, text, copy
//   or open. A call goes through `ShellModel.call`: an emergency number goes to this iPhone's own Phone app, never to
//   the Android phone. No swipe actions: the iPhone's swipe deletes, and this copy of the call log is read only.
// - Above the rows, call history and placing calls carry their "In testing" pills while they show live data (U9 review
//   R4). The footnote says where calls go: out on the Android phone's SIM, in testing, and for now you talk on the
//   Android phone.
// - Owner decision D38 item 3: while the Android phone's last status does not list its call log (`RecentsMode`), the
//   missed calls this iPhone learned from call events take the rows' place, in a list of their own under a header
//   saying that the full call history is not available, with where to allow it; those not seen whose details this
//   iPhone no longer holds are one line under them (`RecentsPresenter.missedList`). There is nothing to filter then:
//   the All / Missed control is not drawn. Their rows act as the call log's do.
// - NF-3: while on display the view tells which list it shows (`ShellReadScreens`): the call log's sees the missed
//   calls its sync brought, the list of their own sees every one it shows; the keypad and other sheets cover it.

import SimCompanionPhone
import SimCompanionShell
import SwiftUI

/// A number whose details are open (from a row's info button, or a tap while calling back is not offered).
struct ShellNumberItem: Hashable, Identifiable {
    let number: String
    var id: String { number }
}

struct ShellRecentsView: View {
    let model: ShellModel
    @State private var presenter = RecentsPresenter()
    /// The conversation "Message" opened.
    @State private var opened: ShellOpenedThread?
    /// The number whose details are open.
    @State private var details: ShellNumberItem?
    @Environment(\.openURL) private var openURL

    var body: some View {
        let context = model.listContext
        let mode = RecentsMode.of(context.features)
        List {
            let testing = context.inTesting(ShellFeature.recentsList)
            if !testing.isEmpty {
                ShellInTestingHeader(features: testing)
                    .listRowSeparator(.hidden)
            }
            switch mode {
            case .callLog: callLogRows(context)
            case .missedCalls: missedCallRows(context)
            }
        }
        .listStyle(.plain)
        .searchable(text: $presenter.query, prompt: Text(shell: .searchPrompt))
        .refreshable { model.perform(.refresh) }
        .navigationTitle(Text(shell: .tabCalls))
        .toolbar {
            if mode == .callLog {
                ToolbarItem(placement: .principal) {
                    Picker(selection: $presenter.filter) {
                        ForEach(RecentsFilter.allCases, id: \.self) { filter in
                            Text(shell: filter.word).tag(filter)
                        }
                    } label: {
                        Text(shell: .tabCalls)
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }
        }
        .navigationDestination(item: $details) { item in
            ShellNumberDestination(model: model, number: item.number)
        }
        .navigationDestination(item: $opened) { thread in
            ShellThreadView(model: model, address: thread.address)
        }
        .shellReadScreen(mode.screen, in: model.readScreens)
    }

    /// The Android phone's call log (D36), with its note or empty state.
    @ViewBuilder private func callLogRows(_ context: ListContext) -> some View {
        let outcome = presenter.list(model.source.store, context: context)
        if let note = outcome.note {
            ShellListNote(note: note)
        }
        if let empty = outcome.empty {
            ShellEmptyStateView(state: empty)
                .listRowSeparator(.hidden)
        }
        Section {
            ForEach(outcome.rows) { row in
                recentRow(row)
            }
        } footer: {
            footnote
        }
    }

    /// No call log served (D38 item 3): the header, the missed calls learned from call events, the earlier line.
    @ViewBuilder private func missedCallRows(_ context: ListContext) -> some View {
        let outcome = presenter.missedList(model.source.store, context: context)
        if let note = outcome.note {
            ShellListNote(note: note)
        }
        VStack(alignment: .leading, spacing: ShellMetrics.grid) {
            ShellListNote(note: outcome.header)
            ShellReasonLine(reason: outcome.allow)
        }
        .listRowSeparator(.hidden)
        if let empty = outcome.empty {
            ShellEmptyStateView(state: empty)
                .listRowSeparator(.hidden)
        }
        Section {
            ForEach(outcome.rows) { missed in
                recentRow(missed.row)
            }
            if outcome.earlier > 0 {
                ShellEarlierMissedCalls(count: outcome.earlier)
            }
        } footer: {
            footnote
        }
    }

    /// Where calls go: out on the Android phone's SIM, in testing (U9 review R4).
    private var footnote: some View {
        Label {
            Text(shell: .recentsNote)
        } icon: {
            Image(systemName: "phone.connection")
        }
        .font(.shell(.footnote))
        .foregroundStyle(ShellTheme.textSecondary)
        .padding(.top, ShellMetrics.grid * 2)
    }

    @ViewBuilder private func recentRow(_ row: RecentRow) -> some View {
        if let number = row.number {
            HStack(spacing: ShellMetrics.grid * 2) {
                Button {
                    tapped(row, number: number)
                } label: {
                    ShellRecentRowView(row: row)
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text(shell: row.tap == .call ? .actionCall : .actionDetails))
                .contextMenu { menu(row, number: number) }
                Button {
                    details = ShellNumberItem(number: number)
                } label: {
                    Image(systemName: "info.circle")
                        .font(.title3)
                        .foregroundStyle(ShellTheme.accent)
                        .frame(minWidth: ShellMetrics.touchMin, minHeight: ShellMetrics.touchMin)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(shell: .actionDetails))
            }
        } else {
            ShellRecentRowView(row: row)
                .padding(.trailing, ShellMetrics.touchMin + ShellMetrics.grid * 2)
        }
    }

    @ViewBuilder private func menu(_ row: RecentRow, number: String) -> some View {
        if row.callBack.isAvailable {
            Button {
                call(number, sim: row.simRef)
            } label: {
                Label {
                    Text(shell: .actionCall)
                } icon: {
                    Image(systemName: "phone")
                }
            }
        }
        if row.message.isAvailable {
            Button {
                opened = ShellOpenedThread(address: number)
            } label: {
                Label {
                    Text(shell: .actionMessage)
                } icon: {
                    Image(systemName: "message")
                }
            }
        }
        Button {
            LocalPasteboard.copy(number)
            model.show(ActionNotice.copied)
        } label: {
            Label {
                Text(shell: .actionCopyNumber)
            } icon: {
                Image(systemName: "doc.on.doc")
            }
        }
    }

    private func tapped(_ row: RecentRow, number: String) {
        switch row.tap {
        case .call: call(number, sim: row.simRef)
        case .details: details = ShellNumberItem(number: number)
        case .none: break
        }
    }

    private func call(_ number: String, sim: Data?) {
        if let url = model.call(number, sim: sim) { openURL(url) }
    }
}

/// One call: the outgoing symbol (outgoing calls only), who, the kind's word and SIM, and the time.
struct ShellRecentRowView: View {
    let row: RecentRow
    @ScaledMetric(relativeTo: .footnote) private var symbolColumn = 18.0

    var body: some View {
        let missed = row.kind.isMissed
        HStack(alignment: .center, spacing: ShellMetrics.grid * 2) {
            // The same column on every row, so that the names line up; only an outgoing call draws its symbol.
            Group {
                if let symbol = row.directionSymbol {
                    Image(systemName: symbol)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(ShellTheme.textSecondary)
                } else {
                    Color.clear
                }
            }
            .frame(width: CGFloat(symbolColumn))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: ShellMetrics.grid / 2) {
                Text(verbatim: ShellFormat.title(row.title))
                    .font(.shell(.body, weight: .semibold))
                    .foregroundStyle(missed ? ShellTheme.tone(.danger) : ShellTheme.textPrimary)
                HStack(spacing: ShellMetrics.grid * 2) {
                    Text(shell: row.kind.word)
                    if let sim = row.sim {
                        Label {
                            Text(verbatim: ShellFormat.sim(sim))
                        } icon: {
                            Image(systemName: "simcard")
                        }
                    }
                }
                .font(.shell(.subheadline))
                .foregroundStyle(ShellTheme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: ShellFormat.listTime(row.startedMs))
                .font(.shell(.subheadline))
                .foregroundStyle(ShellTheme.textSecondary)
        }
        .frame(minHeight: ShellMetrics.touchMin)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Missed calls not seen whose details this iPhone no longer holds (D38 item 3): how many, and why there is no row.
private struct ShellEarlierMissedCalls: View {
    let count: Int

    var body: some View {
        HStack(alignment: .center, spacing: ShellMetrics.grid * 2) {
            Image(systemName: "phone.down")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ShellTheme.tone(.danger))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: ShellMetrics.grid / 2) {
                Text(verbatim: ShellKey.recentsMissedOnlyEarlier.localizedFormat(count))
                    .font(.shell(.body, weight: .semibold))
                    .foregroundStyle(ShellTheme.tone(.danger))
                Text(shell: .recentsMissedOnlyEarlierDetail)
                    .font(.shell(.subheadline))
                    .foregroundStyle(ShellTheme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: ShellMetrics.touchMin)
        .accessibilityElement(children: .combine)
    }
}

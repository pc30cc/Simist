// Calls: Recents (D17-UI-PLAN.md section 8; `RecentsPresenter` decides every row, action and empty state). The Android
// phone's call log as this iPhone holds it, newest first, with All / Missed and search.
//
// - A missed or declined call shows its symbol and word, and its name in the danger colour: never colour alone.
// - A SIM badge only when the Android phone reports more than one SIM.
// - A row opens the number's details (the contact's, when the number is a contact's), where Call, Message and Copy
//   are, with the reason for any that is not offered. A swipe offers Call, and the context menu Call and Copy number;
//   Call only while placing calls is offered. A withheld or unknown caller has nothing to call back, copy or open. A
//   call goes through `ShellModel.call`: an emergency number goes to this iPhone's own Phone app, never to the Android
//   phone. No row places a call on a plain tap.
// - The footnote says where calls go: out on the Android phone's SIM, and for now you talk on the Android phone.

import SimCompanionPhone
import SimCompanionShell
import SwiftUI

struct ShellRecentsView: View {
    let model: ShellModel
    @State private var presenter = RecentsPresenter()
    @Environment(\.openURL) private var openURL

    var body: some View {
        let context = model.listContext
        let outcome = presenter.list(model.source.store, context: context)
        List {
            Section {
                Picker(selection: $presenter.filter) {
                    ForEach(RecentsFilter.allCases, id: \.self) { filter in
                        Text(shell: filter.word).tag(filter)
                    }
                } label: {
                    Text(shell: .tabCalls)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                if let note = outcome.note {
                    ShellListNote(note: note)
                        .listRowBackground(Color.clear)
                }
                if let empty = outcome.empty {
                    ShellEmptyStateView(state: empty)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                ForEach(outcome.rows) { row in
                    recentRow(row)
                        .listRowBackground(Color.clear)
                }
            } footer: {
                Label {
                    Text(shell: .whatWorksCallsNote)
                } icon: {
                    Image(systemName: "phone.connection")
                }
                .font(.footnote)
                .foregroundStyle(ShellTheme.textSecondary)
                .padding(.top, ShellMetrics.grid * 2)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .searchable(text: $presenter.query, prompt: Text(shell: .searchPrompt))
        .refreshable { model.perform(.refresh) }
        .navigationTitle(Text(shell: .tabCalls))
    }

    @ViewBuilder private func recentRow(_ row: RecentRow) -> some View {
        if let number = row.number {
            NavigationLink {
                ShellNumberDestination(model: model, number: number)
            } label: {
                ShellRecentRowView(row: row)
            }
            .accessibilityHint(Text(shell: .actionDetails))
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if row.callBack.isAvailable {
                    Button {
                        call(number, sim: row.simRef)
                    } label: {
                        Label {
                            Text(shell: .actionCall)
                        } icon: {
                            Image(systemName: "phone.fill")
                        }
                    }
                    .tint(Color(shell: ShellTokens.Tile.calls))
                }
            }
            .contextMenu {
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
        } else {
            ShellRecentRowView(row: row)
        }
    }

    private func call(_ number: String, sim: Data?) {
        if let url = model.call(number, sim: sim) { openURL(url) }
    }
}

/// One call: direction symbol, who, kind word, SIM, length and time.
struct ShellRecentRowView: View {
    let row: RecentRow

    var body: some View {
        let missed = row.kind.isMissed
        HStack(alignment: .top, spacing: ShellMetrics.grid * 3) {
            Image(systemName: row.kind.symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(missed ? ShellTheme.tone(.danger) : ShellTheme.textSecondary)
                .frame(minWidth: ShellMetrics.grid * 6)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: ShellMetrics.grid) {
                Text(verbatim: ShellFormat.title(row.title))
                    .font(.shellRow)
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
                    if let length = ShellFormat.duration(row.durationS) {
                        Text(verbatim: length)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(ShellTheme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: ShellFormat.listTime(row.startedMs))
                .font(.footnote)
                .foregroundStyle(ShellTheme.textSecondary)
        }
        .frame(minHeight: ShellMetrics.rowMin)
        .accessibilityElement(children: .combine)
    }
}

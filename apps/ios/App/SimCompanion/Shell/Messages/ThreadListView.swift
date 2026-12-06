// Messages: conversations (D17-UI-PLAN.md section 8; `ThreadListPresenter` decides every row and empty state). The
// Android phone's SMS as this iPhone holds them, newest first, with All / Unread and search.
//
// - Unread: a dot and the count in words ("2 unread messages"), never the dot alone; the tab's badge is their sum.
// - New message only while sending texts is offered (`SMS_SEND` served and linked, or the sample phone).
// - "Load older messages" and its states as the development screen offers them (`ShellSource.olderFooter`); none on
//   the sample phone.
// - No delete, mark read or edit: the Android phone never offers `SMS_MODIFY`.
// - Reading and sending texts carry their "In testing" pills above the list while they show live data (U9 review R4).
// - VoiceOver reads a preview's one-time code as a word, never its digits (`ThreadRow.spokenPreview`, U9 review R2).

import SimCompanionShell
import SwiftUI

struct ShellThreadListView: View {
    let model: ShellModel
    @State private var presenter = ThreadListPresenter()
    @State private var composeShown = false
    /// The conversation a new message was sent to, opened once the compose sheet has gone.
    @State private var opened: ShellOpenedThread?

    var body: some View {
        let context = model.listContext
        let outcome = presenter.list(model.source.store, context: context)
        List {
            Picker(selection: $presenter.filter) {
                ForEach(ThreadFilter.allCases, id: \.self) { filter in
                    Text(shell: filter.word).tag(filter)
                }
            } label: {
                Text(shell: .tabMessages)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            let testing = context.inTesting(ShellFeature.messagesList)
            if !testing.isEmpty {
                ShellInTestingHeader(features: testing)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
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
                NavigationLink {
                    ShellThreadView(model: model, address: row.address)
                } label: {
                    ShellThreadRowView(row: row)
                }
                .listRowBackground(Color.clear)
            }
            if presenter.query.isEmpty, let footer = model.source.olderFooter {
                ShellOlderRow(footer: footer) { model.perform(.loadOlderMessages) }
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .searchable(text: $presenter.query, prompt: Text(shell: .searchPrompt))
        .refreshable { model.perform(.refresh) }
        .navigationTitle(Text(shell: .tabMessages))
        .toolbar {
            if ThreadListPresenter.compose(context).isAvailable {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        composeShown = true
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel(Text(shell: .composeTitle))
                }
            }
        }
        .sheet(isPresented: $composeShown) {
            ShellComposeSheet(model: model) { address in
                opened = ShellOpenedThread(address: address)
            }
        }
        .navigationDestination(item: $opened) { thread in
            ShellThreadView(model: model, address: thread.address)
        }
    }
}

/// A conversation opened from outside the list (after a new message is sent).
struct ShellOpenedThread: Hashable, Identifiable {
    let address: String
    var id: String { address }
}

/// One conversation: who, time, up to two lines of the newest text, unread count in words, SIM.
struct ShellThreadRowView: View {
    let row: ThreadRow
    @ScaledMetric(relativeTo: .body) private var dot = 10.0

    var body: some View {
        HStack(alignment: .top, spacing: ShellMetrics.grid * 3) {
            Circle()
                .fill(row.unread > 0 ? ShellTheme.accent : Color.clear)
                .frame(width: CGFloat(dot), height: CGFloat(dot))
                .padding(.top, ShellMetrics.grid * 1.5)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: ShellMetrics.grid) {
                HStack(alignment: .firstTextBaseline, spacing: ShellMetrics.grid * 2) {
                    Text(verbatim: ShellFormat.title(row.title))
                        .font(.shellRow)
                        .foregroundStyle(ShellTheme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: ShellFormat.listTime(row.lastTimestampMs))
                        .font(.footnote)
                        .foregroundStyle(ShellTheme.textSecondary)
                }
                Text(verbatim: row.preview)
                    .font(.subheadline)
                    .foregroundStyle(ShellTheme.textSecondary)
                    .lineLimit(2)
                    .modifier(ShellSpokenLabel(spoken: row.spokenPreview(codeWord: ShellKey.spokenCode.localized)))
                if row.unread > 0 || row.sim != nil {
                    HStack(spacing: ShellMetrics.grid * 2) {
                        if row.unread > 0 {
                            Text(verbatim: ShellKey.threadsUnreadCount.localizedFormat(row.unread))
                                .foregroundStyle(ShellTheme.accent)
                        }
                        if let sim = row.sim {
                            Label {
                                Text(verbatim: ShellFormat.sim(sim))
                            } icon: {
                                Image(systemName: "simcard")
                            }
                            .foregroundStyle(ShellTheme.textSecondary)
                        }
                    }
                    .font(.footnote.weight(.semibold))
                }
            }
        }
        .frame(minHeight: ShellMetrics.rowMin)
        .accessibilityElement(children: .combine)
    }
}

/// The last row: "Load older messages" (a button) or why there is nothing more to load.
private struct ShellOlderRow: View {
    let footer: OlderFooter
    let load: () -> Void

    var body: some View {
        if footer.isTappable {
            Button(action: load) {
                Text(shell: footer.word)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ShellTheme.accent)
                    .frame(maxWidth: .infinity, minHeight: ShellMetrics.touchMin)
            }
            .buttonStyle(.plain)
        } else {
            Text(shell: footer.word)
                .font(.footnote)
                .foregroundStyle(ShellTheme.textSecondary)
                .frame(maxWidth: .infinity, minHeight: ShellMetrics.touchMin)
                .multilineTextAlignment(.center)
        }
    }
}

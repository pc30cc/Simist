// Contacts (D17-UI-PLAN.md section 8; `ContactsPresenter` decides the sections, rows and empty states): the Android
// phone's contacts as this iPhone holds them, read only. Favourites first, then one section per first letter (Latin
// A–Z, then other scripts in the app language's alphabet, "#" last), with search by name, organization or number in any
// notation. No add, edit, "my card" or photos.

import Foundation
import SimCompanionShell
import SwiftUI

struct ShellContactsView: View {
    let model: ShellModel
    @State private var presenter = ContactsPresenter(letters: ArabicScriptOrder(language: Bundle.main.preferredLocalizations.first))

    var body: some View {
        let outcome = presenter.sections(model.source.store, context: model.listContext)
        List {
            if let note = outcome.note {
                ShellListNote(note: note)
                    .listRowBackground(Color.clear)
            }
            if let empty = outcome.empty {
                ShellEmptyStateView(state: empty)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            ForEach(outcome.rows) { section in
                Section {
                    ForEach(section.rows) { row in
                        NavigationLink {
                            ShellContactDetailView(model: model, contactID: row.id)
                        } label: {
                            ShellContactRowView(row: row)
                        }
                        .listRowBackground(Color.clear)
                    }
                } header: {
                    ShellSectionHeader(section: section)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .searchable(text: $presenter.query, prompt: Text(shell: .searchPrompt))
        .refreshable { model.perform(.refresh) }
        .navigationTitle(Text(shell: .tabContacts))
    }
}

/// A section's title: "Favourites", a letter as written, or "#".
private struct ShellSectionHeader: View {
    let section: ContactSection

    var body: some View {
        Group {
            switch section.title {
            case .favourites: Text(shell: .contactsFavourites)
            case .letter(let letter): Text(verbatim: letter)
            case .other: Text(verbatim: section.id)
            }
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(ShellTheme.textSecondary)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One contact: avatar, name as written, a star for a favourite.
struct ShellContactRowView: View {
    let row: ContactRow

    var body: some View {
        HStack(spacing: ShellMetrics.grid * 3) {
            ShellAvatar(initials: row.initials, tile: row.avatarTile)
            Text(verbatim: row.title)
                .font(.shellRow)
                .foregroundStyle(ShellTheme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if row.starred {
                Image(systemName: "star.fill")
                    .font(.footnote)
                    .foregroundStyle(ShellTheme.tone(.warning))
                    .accessibilityLabel(Text(shell: .contactsFavourites))
            }
        }
        .frame(minHeight: ShellMetrics.rowMin)
        .accessibilityElement(children: .combine)
    }
}

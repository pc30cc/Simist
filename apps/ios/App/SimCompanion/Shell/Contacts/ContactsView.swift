// Contacts (D17-UI-PLAN.md section 8; `ContactsPresenter` decides the sections, rows and empty states): the Android
// phone's contacts as this iPhone holds them, read only. Favourites first, then one section per first letter (Latin
// A–Z, with Turkish's own letters in Turkish, then other scripts in the app language's alphabet and letter forms, "#"
// last), with search by name, organization or number in any notation; on iOS 26 the letters are also a section index
// at the trailing edge (plain sections before; U9 review R9).
// Contacts carries its "In testing" pill above the list while it shows live data (U9 review R4). No add, edit, "my
// card" or photos.
//
// Drawn as the iPhone's own Contacts app draws its list (owner decision D36), light or dark with the iPhone: a large
// title, search, a plain list of names under the system's section headers, the letters as a section index (iOS 26).
// A row is the name alone, as there; the monogram is on the contact's details. Favourites stay a section at the top
// (the iPhone keeps them in the Phone app's own tab; this shell has no such tab).

import Foundation
import SimCompanionShell
import SwiftUI

struct ShellContactsView: View {
    let model: ShellModel
    // The app language picks the Arabic-script order and letter forms, and whether Turkish letters are sections of
    // their own (review L10N-1, L10N-5).
    @State private var presenter = ContactsPresenter(
        letters: ArabicScriptOrder(language: Bundle.main.preferredLocalizations.first),
        latin: LatinSections(language: Bundle.main.preferredLocalizations.first))
    /// The contact whose details are open. A row is a button, not a link, so that it carries no chevron, as on the
    /// iPhone.
    @State private var opened: ShellContactItem?

    var body: some View {
        let context = model.listContext
        let outcome = presenter.sections(model.source.store, context: context)
        List {
            let testing = context.inTesting(ShellFeature.contactsList)
            if !testing.isEmpty {
                ShellInTestingHeader(features: testing)
                    .listRowSeparator(.hidden)
            }
            if let note = outcome.note {
                ShellListNote(note: note)
            }
            if let empty = outcome.empty {
                ShellEmptyStateView(state: empty)
                    .listRowSeparator(.hidden)
            }
            ForEach(outcome.rows) { section in
                Section {
                    ForEach(section.rows) { row in
                        Button {
                            opened = ShellContactItem(id: row.id)
                        } label: {
                            ShellContactRowView(row: row)
                        }
                    }
                } header: {
                    ShellSectionHeader(section: section)
                }
                .modifier(ShellSectionIndexLabel(section: section))
            }
        }
        .modifier(ShellSectionIndex())
        .listStyle(.plain)
        .searchable(text: $presenter.query, prompt: Text(shell: .searchPrompt))
        .refreshable { model.perform(.refresh) }
        .navigationTitle(Text(shell: .tabContacts))
        .navigationDestination(item: $opened) { item in
            ShellContactDetailView(model: model, contactID: item.id)
        }
    }
}

/// A contact whose details are open.
struct ShellContactItem: Hashable, Identifiable {
    let id: UInt64
}

/// A letter section's entry in the section index (iOS 26; before it the sections stay plain). Favourites has none:
/// it is the first section, at the top of the list.
private struct ShellSectionIndexLabel: ViewModifier {
    let section: ContactSection

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            switch section.title {
            case .favourites: content
            case .letter(let letter): content.sectionIndexLabel(Text(verbatim: letter))
            case .other: content.sectionIndexLabel(Text(verbatim: section.id))
            }
        } else {
            content
        }
    }
}

/// The section index shown at the trailing edge of the list (iOS 26).
private struct ShellSectionIndex: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.listSectionIndexVisibility(.visible)
        } else {
            content
        }
    }
}

/// A section's title in the system's own header style: "Favourites", a letter as written, or "#".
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
        .accessibilityAddTraits(.isHeader)
    }
}

/// One contact: the name as written, as the iPhone's Contacts list shows it.
struct ShellContactRowView: View {
    let row: ContactRow

    var body: some View {
        Text(verbatim: row.title)
            .font(.shell(.body))
            .foregroundStyle(ShellTheme.textPrimary)
            .frame(maxWidth: .infinity, minHeight: ShellMetrics.touchMin, alignment: .leading)
    }
}

// A contact's details, and a number's details when it is no contact's (D17-UI-PLAN.md section 8; `ContactsPresenter`
// decides each number's actions). Drawn as the iPhone's own Contacts app draws a contact (owner decision D36), light or
// dark with the iPhone: the monogram large at the top, the name and organization under it, a row of round Message and
// Call buttons, then an inset-grouped section of numbers, each with its type (a custom label as written) above it.
//
// - Message and Call act on the numbers that offer them (`ContactDetail.messageTargets`, `callTargets`): one number
//   at once, several through a menu of the numbers. A button no number offers is not shown; the reasons for what is
//   not offered are listed once under the numbers (`ContactDetail.reasons`). No video, mail or other button the
//   Android phone cannot serve.
// - A number's row calls it on a tap while Call is offered (its number in the accent colour, as on the iPhone); its
//   context menu offers Call and Message when offered, and Copy number always (Copy number is also a VoiceOver action).
// - Each number in a left-to-right isolate. A call goes through `ShellModel.call`: an emergency number goes to this
//   iPhone's own Phone app, never to the Android phone. No add, edit, photos or "my card".

import SimCompanionPhone
import SimCompanionProtocol
import SimCompanionShell
import SwiftUI

/// The details for [number]: its contact's when it is one, else the number alone.
struct ShellNumberDestination: View {
    let model: ShellModel
    let number: String

    var body: some View {
        if let contact = ContactsPresenter.contact(matching: number, in: model.source.store.contactList,
                                                   region: ShellFormat.region) {
            ShellContactDetailView(model: model, contactID: contact.id)
        } else {
            ShellNumberDetailView(model: model, number: number)
        }
    }
}

struct ShellContactDetailView: View {
    let model: ShellModel
    let contactID: UInt64

    var body: some View {
        let contact = model.source.store.contactList.first { $0.id == contactID }
        if let contact {
            ShellDetailList(model: model, detail: ContactsPresenter().detail(contact, context: model.listContext),
                            showsType: true)
        }
    }
}

/// A number that is no contact's: the number, its actions and their reasons.
struct ShellNumberDetailView: View {
    let model: ShellModel
    let number: String

    var body: some View {
        ShellDetailList(model: model, detail: ContactsPresenter.numberDetail(number, context: model.listContext),
                        showsType: false)
    }
}

/// The details screen: header, round actions, numbers, reasons.
private struct ShellDetailList: View {
    let model: ShellModel
    let detail: ContactDetail
    /// The type above each number (a contact's); a lone number has none.
    let showsType: Bool
    /// The conversation Message opened.
    @State private var opened: ShellOpenedThread?
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section {
                header
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
            Section {
                ForEach(detail.numbers) { row in
                    ShellNumberRow(model: model, row: row, showsType: showsType,
                                   call: { call(row.number) }, message: { message(row.number) })
                }
            } footer: {
                if !detail.reasons.isEmpty {
                    VStack(alignment: .leading, spacing: ShellMetrics.grid * 2) {
                        ForEach(detail.reasons, id: \.self) { reason in
                            ShellReasonLine(reason: reason)
                        }
                    }
                    .padding(.top, ShellMetrics.grid)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $opened) { thread in
            ShellThreadView(model: model, address: thread.address)
        }
    }

    /// The monogram, the name and organization, and the round Message and Call buttons.
    private var header: some View {
        VStack(spacing: ShellMetrics.grid * 3) {
            ShellAvatar(initials: detail.initials, large: true)
            VStack(spacing: ShellMetrics.grid) {
                Text(verbatim: detail.title)
                    .font(.shell(.title, weight: .semibold))
                    .foregroundStyle(ShellTheme.textPrimary)
                    .multilineTextAlignment(.center)
                if let organization = detail.organization {
                    Text(verbatim: organization)
                        .font(.shell(.subheadline))
                        .foregroundStyle(ShellTheme.textSecondary)
                        .multilineTextAlignment(.center)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            if !detail.messageTargets.isEmpty || !detail.callTargets.isEmpty {
                HStack(alignment: .top, spacing: ShellMetrics.grid * 3) {
                    if !detail.messageTargets.isEmpty {
                        ShellRoundAction(title: .actionMessage, symbol: "message.fill", targets: detail.messageTargets,
                                         showsType: showsType) { message($0.number) }
                    }
                    if !detail.callTargets.isEmpty {
                        ShellRoundAction(title: .actionCall, symbol: "phone.fill", targets: detail.callTargets,
                                         showsType: showsType) { call($0.number) }
                    }
                }
                .padding(.top, ShellMetrics.grid)
            }
        }
        .padding(.vertical, ShellMetrics.grid * 2)
    }

    private func call(_ number: String) {
        if let url = model.call(number, sim: nil) { openURL(url) }
    }

    private func message(_ number: String) {
        opened = ShellOpenedThread(address: number)
    }
}

/// One number: its type above it, the number in the accent colour while a tap calls it; Call, Message and Copy in its
/// context menu, Copy also as a VoiceOver action.
private struct ShellNumberRow: View {
    let model: ShellModel
    let row: ContactNumberRow
    let showsType: Bool
    let call: () -> Void
    let message: () -> Void

    var body: some View {
        Group {
            if row.call.isAvailable {
                Button(action: call) { content(numberColour: ShellTheme.accent) }
                    .accessibilityHint(Text(shell: .actionCall))
            } else {
                content(numberColour: ShellTheme.textPrimary)
            }
        }
        .contextMenu { menu }
        .accessibilityAction(named: Text(shell: .actionCopyNumber)) { copy() }
    }

    private func content(numberColour: Color) -> some View {
        VStack(alignment: .leading, spacing: ShellMetrics.grid / 2) {
            if showsType {
                Text(verbatim: ShellFormat.phoneType(row.type))
                    .font(.shell(.subheadline))
                    .foregroundStyle(ShellTheme.textPrimary)
            }
            Text(verbatim: row.display)
                .font(.shell(.body))
                .foregroundStyle(numberColour)
        }
        .frame(maxWidth: .infinity, minHeight: ShellMetrics.touchMin, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var menu: some View {
        if row.call.isAvailable {
            Button(action: call) {
                Label {
                    Text(shell: .actionCall)
                } icon: {
                    Image(systemName: "phone")
                }
            }
        }
        if row.message.isAvailable {
            Button(action: message) {
                Label {
                    Text(shell: .actionMessage)
                } icon: {
                    Image(systemName: "message")
                }
            }
        }
        Button(action: copy) {
            Label {
                Text(shell: .actionCopyNumber)
            } icon: {
                Image(systemName: "doc.on.doc")
            }
        }
    }

    private func copy() {
        LocalPasteboard.copy(row.number)
        model.show(ActionNotice.copied)
    }
}

/// A round Message or Call button under the name: acts on the one number, or offers a menu of the numbers.
private struct ShellRoundAction: View {
    let title: ShellKey
    let symbol: String
    let targets: [ContactNumberRow]
    let showsType: Bool
    let act: (ContactNumberRow) -> Void

    var body: some View {
        if targets.count == 1, let only = targets.first {
            Button {
                act(only)
            } label: {
                ShellRoundActionLabel(title: title, symbol: symbol)
            }
            .buttonStyle(.plain)
        } else {
            Menu {
                ForEach(targets) { row in
                    Button {
                        act(row)
                    } label: {
                        ShellNumberChoice(row: row, showsType: showsType)
                    }
                }
            } label: {
                ShellRoundActionLabel(title: title, symbol: symbol)
            }
            .buttonStyle(.plain)
        }
    }
}

/// A number in a menu of numbers: the number, and its type under it.
private struct ShellNumberChoice: View {
    let row: ContactNumberRow
    let showsType: Bool

    var body: some View {
        Text(verbatim: row.display)
        if showsType {
            Text(verbatim: ShellFormat.phoneType(row.type))
        }
    }
}

/// A round action: the symbol in the accent colour on the cell colour, its word under it.
private struct ShellRoundActionLabel: View {
    let title: ShellKey
    let symbol: String
    @ScaledMetric(relativeTo: .title3) private var size = 56.0

    var body: some View {
        VStack(spacing: ShellMetrics.grid * 1.5) {
            Image(systemName: symbol)
                .font(.title3.weight(.medium))
                .foregroundStyle(ShellTheme.accent)
                .frame(width: CGFloat(size), height: CGFloat(size))
                .background(ShellTheme.cell, in: Circle())
                .accessibilityHidden(true)
            Text(shell: title)
                .font(.shell(.caption, weight: .medium))
                .foregroundStyle(ShellTheme.accent)
                .multilineTextAlignment(.center)
        }
        .frame(minWidth: CGFloat(size) + ShellMetrics.grid * 4, minHeight: ShellMetrics.touchMin)
        .contentShape(Rectangle())
    }
}

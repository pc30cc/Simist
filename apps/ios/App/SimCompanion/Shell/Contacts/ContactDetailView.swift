// A contact's details, and a number's details when it is no contact's (D17-UI-PLAN.md section 8; `ContactsPresenter`
// decides each number's actions). Each number with its type (a custom label as written) in a left-to-right isolate.
// Call only while placing calls is offered, Message only while sending texts is; Copy always. When Call or Message is
// not offered, its one reason is shown once under the numbers. A call goes through `ShellModel.call`: an emergency
// number goes to this iPhone's own Phone app, never to the Android phone. No add, edit or photos.

import SimCompanionPhone
import SimCompanionProtocol
import SimCompanionShell
import SwiftUI

/// The details for [number]: its contact's when it is one, else the number alone.
struct ShellNumberDestination: View {
    let model: ShellModel
    let number: String

    var body: some View {
        if let contact = ContactsPresenter.contact(matching: number, in: model.source.store.contactList) {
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
        let context = model.listContext
        let contact = model.source.store.contactList.first { $0.id == contactID }
        ScrollView {
            if let contact {
                let detail = ContactsPresenter().detail(contact, context: context)
                VStack(spacing: ShellMetrics.cardGap) {
                    VStack(spacing: ShellMetrics.grid * 2) {
                        ShellAvatar(initials: detail.initials, tile: detail.avatarTile, large: true)
                        Text(verbatim: detail.title)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(ShellTheme.textPrimary)
                            .multilineTextAlignment(.center)
                        if let organization = detail.organization {
                            Text(verbatim: organization)
                                .font(.subheadline)
                                .foregroundStyle(ShellTheme.textSecondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)
                    ShellNumbersCard(model: model, numbers: detail.numbers)
                }
                .padding(.horizontal, ShellMetrics.screenMargin)
                .padding(.vertical, ShellMetrics.grid * 4)
            }
        }
        .shellScreenBackground()
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A number that is no contact's: the number, its actions and their reasons.
struct ShellNumberDetailView: View {
    let model: ShellModel
    let number: String

    var body: some View {
        let row = ContactsPresenter.numberRow(number, context: model.listContext)
        ScrollView {
            VStack(spacing: ShellMetrics.cardGap) {
                VStack(spacing: ShellMetrics.grid * 2) {
                    ShellAvatar(initials: "", tile: ContactsPresenter.avatarTile(number), large: true)
                    Text(verbatim: row.display)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(ShellTheme.textPrimary)
                        .environment(\.layoutDirection, .leftToRight)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                ShellNumbersCard(model: model, numbers: [row], showsType: false)
            }
            .padding(.horizontal, ShellMetrics.screenMargin)
            .padding(.vertical, ShellMetrics.grid * 4)
        }
        .shellScreenBackground()
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The numbers with Call, Message and Copy, and the reasons once for what is not offered.
private struct ShellNumbersCard: View {
    let model: ShellModel
    let numbers: [ContactNumberRow]
    var showsType = true
    @Environment(\.openURL) private var openURL

    var body: some View {
        ShellCard {
            ForEach(numbers) { row in
                VStack(alignment: .leading, spacing: ShellMetrics.grid * 2) {
                    VStack(alignment: .leading, spacing: ShellMetrics.grid / 2) {
                        if showsType {
                            Text(verbatim: ShellFormat.phoneType(row.type))
                                .font(.footnote)
                                .foregroundStyle(ShellTheme.textSecondary)
                        }
                        Text(verbatim: row.display)
                            .font(.shellRow)
                            .foregroundStyle(ShellTheme.textPrimary)
                    }
                    .accessibilityElement(children: .combine)
                    // In one line when they fit, else one under the other (long words, large text).
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: ShellMetrics.grid * 2) { actions(row) }
                        VStack(alignment: .leading, spacing: ShellMetrics.grid * 2) { actions(row) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(reasons, id: \.self) { reason in
                ShellReasonLine(reason: reason)
            }
        }
    }

    @ViewBuilder private func actions(_ row: ContactNumberRow) -> some View {
        if row.call.isAvailable {
            ShellActionChip(title: .actionCall, symbol: "phone.fill") {
                if let url = model.call(row.number, sim: nil) { openURL(url) }
            }
        }
        if row.message.isAvailable {
            NavigationLink {
                ShellThreadView(model: model, address: row.number)
            } label: {
                ShellActionChipLabel(title: .actionMessage, symbol: "message.fill")
            }
            .buttonStyle(.plain)
        }
        ShellActionChip(title: .actionCopyNumber, symbol: "doc.on.doc") {
            LocalPasteboard.copy(row.number)
            model.show(ActionNotice.copied)
        }
    }

    /// Why Call or Message is not offered, each reason once.
    private var reasons: [ShellKey] {
        var out: [ShellKey] = []
        for row in numbers {
            for state in [row.call, row.message] {
                if case .unavailable(let reason?) = state, !out.contains(reason) { out.append(reason) }
            }
        }
        return out
    }
}

/// A small action under a number.
struct ShellActionChip: View {
    let title: ShellKey
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ShellActionChipLabel(title: title, symbol: symbol)
        }
        .buttonStyle(.plain)
    }
}

struct ShellActionChipLabel: View {
    let title: ShellKey
    let symbol: String

    var body: some View {
        Label {
            Text(shell: title)
        } icon: {
            Image(systemName: symbol)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(ShellTheme.accent)
        .padding(.horizontal, ShellMetrics.grid * 3)
        .frame(minHeight: ShellMetrics.touchMin)
        .background(ShellTheme.cardTint, in: Capsule())
        .contentShape(Capsule())
    }
}

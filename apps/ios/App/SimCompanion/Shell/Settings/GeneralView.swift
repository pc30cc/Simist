// "General" (D17-UI-PLAN.md section 8, Settings; step U10): the app's language and its notifications, as they are now,
// with the way to change them. Both live in this app's page of the Settings app: the shell never overrides the
// language in the app (the app ships four localizations, D34, each named in its own language: `ShellLanguage`), and
// notification permission is iOS's (asked once on Ready). The notification state is read again whenever the app
// becomes active (`UNUserNotificationCenter`), so coming back from the Settings app shows the new one. Message
// notifications show their text today, and the Notifications card says so with the "Not yet" row for private message
// previews and its reason (COPY-RULES.md section 5; review H4), as Settings' "Not available yet" card does.
// The live phone's page also holds "Names from Contacts" (spec §18, `ContactNamesSwitch`): names from this iPhone's own
// Contacts for numbers the Android phone has no name for, off until turned on; iOS asks for Contacts access only then.

import SimCompanionPhone
import SimCompanionShell
import SwiftUI
import UIKit
import UserNotifications

struct GeneralView: View {
    let context: FeatureContext
    /// The live phone's "Names from Contacts" switch; nil for the sample phone (it reads no contacts of this iPhone).
    var names: ContactNamesSwitch?
    @State private var access: NotificationAccess?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ShellMetrics.cardGap) {
                ShellCard {
                    Text(shell: .generalLanguage)
                        .font(.shellCardTitle)
                        .foregroundStyle(ShellTheme.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    if let language = ShellLanguage.of(localization: Bundle.main.preferredLocalizations.first) {
                        Text(verbatim: language.endonym)
                            .font(.shellRow)
                            .foregroundStyle(ShellTheme.textPrimary)
                    }
                    Text(shell: .generalLanguageNote)
                        .font(.shell(.subheadline))
                        .foregroundStyle(ShellTheme.textSecondary)
                }
                ShellCard {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: ShellMetrics.grid * 2) {
                            notificationsTitle
                            Spacer(minLength: ShellMetrics.grid * 2)
                            notificationsPill
                        }
                        VStack(alignment: .leading, spacing: ShellMetrics.grid) {
                            notificationsTitle
                            notificationsPill
                        }
                    }
                    Text(shell: .generalNotificationsNote)
                        .font(.shell(.subheadline))
                        .foregroundStyle(ShellTheme.textSecondary)
                    if let previews = UnavailableRow(feature: .privateMessagePreviews, context: context) {
                        previews
                    }
                }
                if let names {
                    ContactNamesCard(names: names)
                }
                SecondaryButton(title: .actionOpenSettings) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            .padding(.horizontal, ShellMetrics.screenMargin)
            .padding(.top, ShellMetrics.grid * 2)
            .padding(.bottom, ShellMetrics.sectionGap)
        }
        .navigationTitle(Text(shell: SettingsPage.general.title))
        .task(id: scenePhase) {
            if scenePhase == .active { access = await Self.notificationAccess() }
        }
    }

    private var notificationsTitle: some View {
        Text(shell: .generalNotifications)
            .font(.shellCardTitle)
            .foregroundStyle(ShellTheme.textPrimary)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var notificationsPill: some View {
        if let access {
            StatusPill(word: access.word, tone: access.tone)
        }
    }

    /// This app's notification permission now.
    private static func notificationAccess() async -> NotificationAccess {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: accessOf(settings.authorizationStatus))
            }
        }
    }

    nonisolated private static func accessOf(_ status: UNAuthorizationStatus) -> NotificationAccess {
        switch status {
        case .authorized, .ephemeral: return .allowed
        case .provisional: return .quiet
        case .denied: return .off
        case .notDetermined: return .notAsked
        @unknown default: return .notAsked
        }
    }
}

/// "Names from Contacts" (spec §18; `ContactNamesSetting`): the switch, what it does, and why names cannot be read
/// when iOS does not allow it (changed in this app's page of the Settings app, the page's "Open Settings").
private struct ContactNamesCard: View {
    let names: ContactNamesSwitch

    var body: some View {
        let setting = ContactNamesSetting(on: names.isOn, access: names.access)
        ShellCard {
            Text(shell: setting.title)
                .font(.shellCardTitle)
                .foregroundStyle(ShellTheme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Toggle(isOn: Binding(get: { names.isOn }, set: { names.set($0) })) {
                Text(shell: setting.toggle)
                    .font(.shellRow)
                    .foregroundStyle(ShellTheme.textPrimary)
            }
            .tint(ShellTheme.accent)
            .disabled(names.busy)
            Text(shell: setting.note)
                .font(.shell(.subheadline))
                .foregroundStyle(ShellTheme.textSecondary)
            if let issue = setting.issue {
                Text(shell: issue)
                    .font(.shell(.subheadline))
                    .foregroundStyle(ShellTheme.textPrimary)
            }
        }
    }
}

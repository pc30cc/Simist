import Foundation
import UIKit
import UniformTypeIdentifiers

/// What the person copies with the app's copy buttons (an SMS text, a one-time code, a link in a message, a number):
/// kept on this iPhone only (`localOnly`: no Universal Clipboard to the person's other devices) and taken off the
/// pasteboard by iOS after `lifetime` (PRIVACY_DATA_MAP RC5). Text the system's own selection menu copies (the USSD
/// sheet's selectable lines) does not pass through here.
@MainActor
enum LocalPasteboard {
    /// Seconds a copied item stays on the pasteboard.
    static let lifetime: TimeInterval = 120

    static func copy(_ text: String) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: options())
    }

    static func copy(_ url: URL) {
        UIPasteboard.general.setItems([[UTType.url.identifier: url]], options: options())
    }

    private static func options() -> [UIPasteboard.OptionsKey: Any] {
        [.localOnly: true, .expirationDate: Date().addingTimeInterval(lifetime)]
    }
}

// Shell texts come from the Shell table only (`Shell.strings`, `Shell.stringsdict`), never from the development table
// and never as literals (scripts/check-shell-ui.sh, class literal_text). Every key is a `ShellKey` case, checked in seven
// languages by ShellCatalogTests and scripts/check-l10n.py --ios.

import SwiftUI
import SimCompanionShell

extension Text {
    /// A shell text without arguments, in the app's language.
    init(shell key: ShellKey) {
        self.init(LocalizedStringKey(key.rawValue), tableName: ShellKey.table)
    }
}

extension Text {
    /// Shell texts without arguments, one paragraph each, as one text (a confirmation dialog's message is one text).
    init(shell keys: [ShellKey]) {
        let paragraphs = keys.map(\.localized).joined(separator: "\n\n")
        self.init(verbatim: paragraphs)
    }
}

extension ShellKey {
    /// The text in the app's language, from the Shell table.
    var localized: String {
        Bundle.main.localizedString(forKey: rawValue, value: nil, table: ShellKey.table)
    }

    /// The text with its positional arguments (`%1$lld`, `%1$@`) filled in for the current locale; a count key reads
    /// its plural forms from Shell.stringsdict.
    func localizedFormat(_ arguments: CVarArg...) -> String {
        String(format: localized, locale: Locale.current, arguments: arguments)
    }
}

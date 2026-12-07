// Adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5): ios/Tether/Views/RichText.swift, by way of
// this app's Messages/RichText.swift (`RichTextCache.render`).
// Copyright (c) 2026 The Tether authors. MIT licence: THIRD_PARTY_NOTICES.
// Changes: drawing only, no cache of its own: the parsed message comes from `RichTextCache`, the one cache of parsed
// texts, which Unpair and a new pairing clear (`PhoneCenter.clear`; PRIVACY_DATA_MAP C8, RC3; U9 review R1, R6). The
// shell's token colours; a number is a link only while placing calls is offered; postal addresses stay plain text; a
// one-time code is no link while VoiceOver runs (its "Copy code" action stays; `SpokenText`, U9 review R2).

import SimCompanionPhone
import SwiftUI

/// A message body as the shell's bubble draws it: sender formatting (*bold*, _italic_, ~strike~, `code`), links, e-mail
/// addresses, numbers (while calls are offered) and one-time codes as links the bubble handles, in token colours. Built
/// from the parsed message on each draw; nothing is kept here, and nothing is logged.
@MainActor
enum ShellRichText {
    nonisolated static let codeScheme = "shell-code"
    nonisolated static let phoneScheme = "shell-phone"

    /// [codeAsLink]: false while VoiceOver runs, so that the code's digits are not offered as a link to read out.
    static func render(_ p: ParsedMessage, mine: Bool, canCall: Bool, codeAsLink: Bool) -> AttributedString {
        var a = AttributedString(p.text)
        for s in p.styles {
            guard let r = Range(s.range, in: a) else { continue }
            var intent = a[r].inlinePresentationIntent ?? []
            if s.style.contains(.bold) { intent.insert(.stronglyEmphasized) }
            if s.style.contains(.italic) { intent.insert(.emphasized) }
            if s.style.contains(.strike) { intent.insert(.strikethrough) }
            if s.style.contains(.mono) { intent.insert(.code) }
            a[r].inlinePresentationIntent = intent
        }
        let linkColour = mine ? ShellTheme.buttonLabel : ShellTheme.accent
        for e in p.entities {
            guard let r = Range(e.range, in: a) else { continue }
            switch e.kind {
            case .link(let url):
                a[r].link = url
            case .email(let address):
                guard let url = URL(string: "mailto:\(address)") else { continue }
                a[r].link = url
            case .phone(let number):
                guard canCall, let url = URL(string: "\(phoneScheme):\(number)") else { continue }
                a[r].link = url
            case .address:
                continue
            case .code(let code):
                if codeAsLink, let url = URL(string: "\(codeScheme):\(code)") { a[r].link = url }
                a[r].inlinePresentationIntent = (a[r].inlinePresentationIntent ?? []).union(.stronglyEmphasized)
                a[r].backgroundColor = mine ? ShellTheme.backgroundTop.opacity(0.35) : ShellTheme.accent.opacity(0.28)
                a[r].foregroundColor = mine ? ShellTheme.buttonLabel : ShellTheme.textPrimary
                continue
            }
            a[r].foregroundColor = linkColour
            a[r].underlineStyle = .single
        }
        if p.rightToLeft {
            // Left-to-right isolate … pop isolate, inserted back to front so earlier ranges stay valid.
            for range in p.isolates.sorted(by: { $0.location > $1.location }) {
                guard let r = Range(range, in: a) else { continue }
                a.characters.insert(PhoneFormat.pdi, at: r.upperBound)
                a.characters.insert(PhoneFormat.lri, at: r.lowerBound)
            }
        }
        return a
    }
}

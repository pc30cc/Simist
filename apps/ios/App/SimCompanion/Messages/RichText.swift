// Adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5): ios/Tether/Views/RichText.swift
// Copyright (c) 2026 The Tether authors. MIT licence: THIRD_PARTY_NOTICES.
// Changes: keyed by this app's thread item id; our URL schemes; system colours instead of Tether's asset colour.

import SimCompanionPhone
import SwiftUI

/// Turns a message body into display text: links, e-mail, phone numbers, addresses and one-time codes are tappable,
/// sender formatting (*bold*, _italic_, ~strike~, `code`) is applied, and in right-to-left messages every
/// left-to-right item (URL, number, code) is wrapped in a bidi isolate so it cannot pull the surrounding Persian text
/// out of order. Results are cached per message and bubble colour. Never logged.
@MainActor
final class RichTextCache {
    static let shared = RichTextCache()
    struct Entry { let text: AttributedString; let parsed: ParsedMessage }
    private var cache: [String: Entry] = [:]
    /// Internal schemes the bubbles handle themselves (see `RichTextAction`).
    nonisolated static let codeScheme = "sc-code", phoneScheme = "sc-phone", addressScheme = "sc-address"

    func entry(id: String, body: String, mine: Bool) -> Entry {
        let key = "\(id)|\(mine ? 1 : 0)|\(body.count)|\(body.hashValue)"
        if let e = cache[key] { return e }
        if cache.count > 3000 { cache.removeAll(keepingCapacity: true) }
        let parsed = MessageText.parse(body)
        let e = Entry(text: Self.render(parsed, mine: mine), parsed: parsed)
        cache[key] = e
        return e
    }

    func clear() { cache.removeAll() }

    static func render(_ p: ParsedMessage, mine: Bool) -> AttributedString {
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
        let linkColor: Color = mine ? .white : .accentColor
        for e in p.entities {
            guard let r = Range(e.range, in: a) else { continue }
            switch e.kind {
            case .link(let url):
                a[r].link = url
            case .email(let addr):
                a[r].link = URL(string: "mailto:\(addr)")
            case .phone(let num):
                a[r].link = URL(string: "\(phoneScheme):\(num)")
            case .address(let text):
                var c = URLComponents()
                c.scheme = addressScheme
                c.path = text
                a[r].link = c.url
            case .code(let code):
                a[r].link = URL(string: "\(codeScheme):\(code)")
                a[r].inlinePresentationIntent = (a[r].inlinePresentationIntent ?? []).union(.stronglyEmphasized)
                a[r].backgroundColor = mine ? Color.black.opacity(0.22) : Color.accentColor.opacity(0.28)
                a[r].kern = 1.2
                a[r].foregroundColor = mine ? .white : .primary
                continue
            }
            a[r].foregroundColor = linkColor
            a[r].underlineStyle = .single
        }
        if p.rightToLeft {
            // Left-to-right isolate … pop isolate, inserted back to front so earlier ranges stay valid.
            for range in p.isolates.sorted(by: { $0.location > $1.location }) {
                guard let r = Range(range, in: a) else { continue }
                a.characters.insert("\u{2069}", at: r.upperBound)
                a.characters.insert("\u{2066}", at: r.lowerBound)
            }
        }
        return a
    }
}

/// What a tap on an item in a bubble does.
enum RichTextAction {
    case copyCode(String)
    case phone(String)
    case system(URL)

    init(_ url: URL) {
        switch url.scheme {
        case RichTextCache.codeScheme: self = .copyCode(String(url.absoluteString.dropFirst(RichTextCache.codeScheme.count + 1)))
        case RichTextCache.phoneScheme: self = .phone(String(url.absoluteString.dropFirst(RichTextCache.phoneScheme.count + 1)))
        case RichTextCache.addressScheme:
            var c = URLComponents(string: "https://maps.apple.com/")!
            c.queryItems = [URLQueryItem(name: "q", value: URLComponents(url: url, resolvingAgainstBaseURL: false)?.path ?? "")]
            self = .system(c.url!)
        default: self = .system(url)
        }
    }
}

// Text the shell's lists build from data (D17-UI-PLAN.md section 5, "RTL"; COPY-RULES.md section 10): a row's title,
// a SIM's name, list times and call durations. Names, numbers, SIM labels and carriers are shown as written (numbers
// in their left-to-right isolate from `PhoneFormat.display`); times, dates and durations follow the locale.

import Foundation
import SimCompanionShell

enum ShellFormat {
    /// The iPhone's region (ISO 3166), whose national number plan groups numbers, as `PhoneCenter.region`
    /// (`PhoneFormat.format` reads the code in either case).
    static var region: String? { Locale.current.region?.identifier }

    /// A row's title: a name or a number as written, or a localized word ("No caller ID").
    static func title(_ title: RowTitle) -> String {
        switch title {
        case .name(let name): return name
        case .number(let number): return number
        case .label(let key): return key.localized
        }
    }

    /// A SIM's label or carrier as written, or "SIM n".
    static func sim(_ name: SimName) -> String {
        switch name {
        case .label(let label): return label
        case .carrier(let carrier): return carrier
        case .numbered(let n): return ShellKey.simNumbered.localizedFormat(n)
        }
    }

    /// A phone type's word, or the contact's own label as written.
    static func phoneType(_ type: PhoneTypeLabel) -> String {
        switch type {
        case .word(let key): return key.localized
        case .custom(let label): return label
        }
    }

    static func date(_ ms: UInt64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
    }

    /// A list's time: the time today, "Yesterday", the weekday within the last week, else the date.
    static func listTime(_ ms: UInt64, now: Date = Date()) -> String {
        let date = Self.date(ms)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(date) { return ShellKey.timeYesterday.localized }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: now)).day ?? Int.max
        if days >= 0 && days < 7 { return date.formatted(.dateTime.weekday(.wide)) }
        return date.formatted(date: .numeric, time: .omitted)
    }

    /// The line above a conversation's items: date and time.
    static func timeLine(_ ms: UInt64) -> String {
        Self.date(ms).formatted(date: .abbreviated, time: .shortened)
    }

    /// A call's length ("2:05", "1:02:05"); nil for a call that did not connect.
    static func duration(_ seconds: UInt32) -> String? {
        guard seconds > 0 else { return nil }
        let pattern: Duration.TimeFormatStyle.Pattern = seconds >= 3600 ? .hourMinuteSecond : .minuteSecond
        return Duration.seconds(Int64(seconds)).formatted(.time(pattern: pattern))
    }
}

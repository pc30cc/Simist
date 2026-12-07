// The time column of the shell's lists (Recents, Messages; D36: as the iPhone's own Phone and Messages apps): the time
// for today, "Yesterday", the weekday within the last week, else the short date. The view formats each style with the
// system's date formatting for the iPhone's locale and calendar (ShellFormat.listTime); this decides which style, on
// the calendar it is given, so that a day boundary is the user's own midnight.

import Foundation

public enum ListTimeStyle: String, Sendable, CaseIterable {
    /// Today: the time ("09:41").
    case time
    /// The day before today: the word "Yesterday".
    case yesterday
    /// Two to six days ago: the weekday's name.
    case weekday
    /// Earlier, or a date after today (a clock set wrong): the short date.
    case date

    /// The style for [date], seen at [now] in [calendar] (its time zone decides where days begin).
    public static func of(_ date: Date, now: Date, calendar: Calendar) -> ListTimeStyle {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: now)).day
        switch days {
        case 0?: return .time
        case 1?: return .yesterday
        case let d? where (2...6).contains(d): return .weekday
        default: return .date
        }
    }
}

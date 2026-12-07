// Host tests of the shell's light and dark colours (owner decision D36, ShellAppearance.swift) and of the list's time
// column (ListTime.swift): every role is one of the iPhone's own colours, surfaces are light in light and dark in dark,
// words keep their contrast on every surface in both appearances (the system's documented default values), status
// words never use the light orange or green, and the time column picks today's time, "Yesterday", the weekday or the
// date by the calendar's own days. Synthetic dates only.

import Foundation
@testable import SimCompanionShell
import Testing

@Suite struct ShellAppearanceTests {
    @Test func everyRoleIsASystemColourAndEveryTextRoleHasAThreshold() {
        #expect(Set(ShellRole.allCases.map(\.system)).isSubset(of: Set(SystemColor.allCases)))
        #expect(ShellRole.textPrimary.system == .label && ShellRole.textSecondary.system == .secondaryLabel)
        #expect(ShellRole.accent.system == .systemBlue && ShellRole.danger.system == .systemRed)
        #expect(ShellRole.callButton.system == .systemGreen && ShellRole.glyphOnColour.system == .white)
        #expect(ShellRole.background.system == .systemBackground)
        #expect(ShellRole.groupedBackground.system == .systemGroupedBackground)
        #expect(ShellRole.cell.system == .secondarySystemGroupedBackground)
        #expect(Set(ShellAppearance.textRoles.keys) == [.textPrimary, .textSecondary, .accent, .danger])
        #expect(ShellAppearance.textRoles[.textPrimary] == 7.0)
    }

    @Test func surfacesFollowTheAppearanceAndTextInvertsWithThem() {
        for surface in ShellAppearance.textSurfaces + [.keypadKey] {
            let light = surface.system.reference(.light), dark = surface.system.reference(.dark)
            #expect(light.opacity == 1 && dark.opacity == 1, "\(surface) is opaque")
            #expect(light.color.relativeLuminance > 0.7, "\(surface) in light: \(light.color.hex)")
            #expect(dark.color.relativeLuminance < 0.05, "\(surface) in dark: \(dark.color.hex)")
        }
        let label = ShellRole.textPrimary.system
        #expect(label.reference(.light).color.relativeLuminance < 0.01)
        #expect(label.reference(.dark).color.relativeLuminance > 0.99)
        // Nothing of the forced dark look is left on a text surface: none is a dark token in light.
        let darkTokens: Set<ShellColor> = [ShellTokens.Background.top, ShellTokens.Background.middle,
                                           ShellTokens.Background.bottom, ShellTokens.Background.flat, ShellTokens.Card.solid]
        for surface in ShellAppearance.textSurfaces {
            #expect(!darkTokens.contains(surface.system.reference(.light).color))
        }
    }

    @Test func wordsKeepTheirContrastOnEverySurfaceInBothAppearances() {
        for appearance in ColorAppearance.allCases {
            for (role, least) in ShellAppearance.textRoles {
                for surface in ShellAppearance.textSurfaces {
                    let background = surface.system.reference(appearance).color
                    let text = ShellAppearance.resolved(role, on: surface, appearance)
                    let ratio = text.contrast(with: background)
                    #expect(ratio >= least, "\(role) on \(surface) in \(appearance): \(ratio)")
                }
            }
        }
        // The figures the design note quotes: secondary lines in light, the missed-call red in light.
        let secondary = ShellAppearance.resolved(.textSecondary, on: .groupedBackground, .light)
        #expect(abs(secondary.contrast(with: ShellColor(0xF2F2F7)) - 3.27) < 0.05)
        let red = ShellAppearance.resolved(.danger, on: .background, .light)
        #expect(abs(red.contrast(with: ShellColor(0xFFFFFF)) - 3.55) < 0.05)
    }

    @Test func keypadDigitsAndReceivedMessagesReadOnTheirFills() {
        for appearance in ColorAppearance.allCases {
            for fill in [ShellRole.keypadKey, .incomingBubble] {
                let colour = fill.system.reference(appearance).color
                #expect(ShellAppearance.resolved(.textPrimary, on: fill, appearance).contrast(with: colour) >= 7,
                        "\(fill) in \(appearance)")
                // The key or bubble stands out from the plain background (a visible shape, not only its text).
                let background = ShellRole.background.system.reference(appearance).color
                #expect(colour.contrast(with: background) >= 1.2, "\(fill) in \(appearance)")
            }
        }
    }

    @Test func statusWordsNeverUseTheLightOrangeOrGreen() {
        for tone in StatusTone.allCases {
            let word = ShellRole.toneText(tone)
            #expect(ShellAppearance.textRoles[word] != nil, "\(tone): \(word) is a text role")
            #expect(word.system != .systemOrange && word.system != .systemGreen, "\(tone)")
        }
        #expect(ShellRole.toneText(.danger) == .danger && ShellRole.toneText(.warning) == .textPrimary)
        // The symbols keep the tone's colour.
        #expect(ShellRole.tone(.warning).system == .systemOrange && ShellRole.tone(.success).system == .systemGreen)
        #expect(ShellRole.tone(.info).system == .systemBlue && ShellRole.tone(.danger).system == .systemRed)
        #expect(ShellRole.tone(.neutral).system == .secondaryLabel)
        // The orange is too light for words on a light background: the reason for toneText.
        let orange = ShellAppearance.resolved(.warning, on: .background, .light)
        #expect(orange.contrast(with: ShellColor(0xFFFFFF)) < 3)
    }

    @Test func aMonogramsInitialsAreLargeTextOnGrey() {
        for appearance in ColorAppearance.allCases {
            let grey = ShellRole.monogram.system.reference(appearance).color
            let glyph = ShellRole.glyphOnColour.system.reference(appearance).color
            #expect(glyph.contrast(with: grey) >= 3, "\(appearance)") // large text (WCAG 1.4.3)
        }
    }

    @Test func translucentColoursAreDrawnOverTheirSurface() {
        let c = ReferenceColor(0x000000, opacity: 0.5)
        #expect(c.over(ShellColor(0xFFFFFF)) == ShellColor(0x808080))
        #expect(ReferenceColor(0x123456).over(ShellColor(0xFFFFFF)) == ShellColor(0x123456))
    }
}

@Suite struct ListTimeTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    /// 2031-03-12 (a Wednesday) at [hour]:[minute] UTC, plus [days].
    private func at(_ hour: Int, _ minute: Int = 0, days: Int = 0) -> Date {
        let base = calendar.date(from: DateComponents(year: 2031, month: 3, day: 12, hour: hour, minute: minute))!
        return calendar.date(byAdding: .day, value: days, to: base)!
    }

    @Test func todayYesterdayTheWeekAndEarlier() {
        let now = at(9, 41)
        #expect(ListTimeStyle.of(at(0, 0), now: now, calendar: calendar) == .time)
        #expect(ListTimeStyle.of(at(9, 40), now: now, calendar: calendar) == .time)
        #expect(ListTimeStyle.of(at(23, 59, days: -1), now: now, calendar: calendar) == .yesterday)
        #expect(ListTimeStyle.of(at(0, 0, days: -1), now: now, calendar: calendar) == .yesterday)
        #expect(ListTimeStyle.of(at(23, 59, days: -2), now: now, calendar: calendar) == .weekday)
        #expect(ListTimeStyle.of(at(0, 0, days: -6), now: now, calendar: calendar) == .weekday)
        // A week ago is the same weekday as today: the date, so the two never read alike.
        #expect(ListTimeStyle.of(at(12, 0, days: -7), now: now, calendar: calendar) == .date)
        #expect(ListTimeStyle.of(at(12, 0, days: -400), now: now, calendar: calendar) == .date)
        // A time after now today is still today; a later day (a clock set wrong) is a date.
        #expect(ListTimeStyle.of(at(22, 0), now: now, calendar: calendar) == .time)
        #expect(ListTimeStyle.of(at(1, 0, days: 1), now: now, calendar: calendar) == .date)
    }

    @Test func daysBeginAtTheCalendarsOwnMidnight() {
        // 23:30 UTC on the 11th is the 12th in Tehran (UTC+3:30): today there, yesterday in UTC.
        let now = at(9, 41)
        let late = at(23, 30, days: -1)
        var tehran = calendar
        tehran.timeZone = TimeZone(secondsFromGMT: 3 * 3600 + 1800)!
        #expect(ListTimeStyle.of(late, now: now, calendar: calendar) == .yesterday)
        #expect(ListTimeStyle.of(late, now: now, calendar: tehran) == .time)
    }
}

// The note after an action (`ActionNotice`, U9): "Copied", what the sample phone did not do ("Sample phone: nothing was
// sent"), an emergency number's "use this iPhone's own Phone app", or the live phone's refusal in the shell's words.
// A symbol and a word on a card at the bottom, never colour alone; it goes after a few seconds or on a tap. Each tab
// and each sheet draws it, so it shows above whatever is in front; `ShellModel.show` announces it to VoiceOver once and
// times it.

import SimCompanionShell
import SwiftUI

struct ShellNoticeHost: ViewModifier {
    let model: ShellModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let notice = model.notice {
                    ShellNoticeCard(notice: notice)
                        .padding(.horizontal, ShellMetrics.screenMargin)
                        .padding(.bottom, ShellMetrics.grid * 2)
                        .onTapGesture { model.show(nil as ActionNotice?) }
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: model.noticeSerial)
    }
}

private struct ShellNoticeCard: View {
    let notice: ActionNotice

    var body: some View {
        Label {
            Text(shell: notice.text)
                .foregroundStyle(ShellTheme.textPrimary)
        } icon: {
            Image(systemName: notice.symbol)
                .foregroundStyle(ShellTheme.tone(notice.tone))
        }
        .font(.shell(.subheadline, weight: .semibold))
        .padding(.horizontal, ShellMetrics.grid * 4)
        .padding(.vertical, ShellMetrics.grid * 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ShellTheme.cardSolid, in: RoundedRectangle(cornerRadius: ShellMetrics.innerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: ShellMetrics.innerRadius, style: .continuous)
                .strokeBorder(ShellTheme.tone(notice.tone).opacity(0.6), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }
}

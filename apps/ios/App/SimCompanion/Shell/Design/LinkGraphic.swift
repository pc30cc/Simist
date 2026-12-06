// The two phones and the link between them (Welcome and Ready; D17-UI-PLAN.md section 8). Decorative: the screen's
// words say what it means, so VoiceOver skips it. The dotted line moves only while the link is "Linked" and Reduce
// Motion is off; otherwise it stands still. It mirrors with the layout like the rest of the screen (it carries no
// number or code): the HStack puts the iPhone on the trailing side in ar, fa and ur, and the line, a Shape drawn from
// minX to maxX that SwiftUI does not flip by itself, is flipped with it, so its dots always move toward the Android
// phone (U8 review R5).

import SwiftUI
import SimCompanionShell

struct LinkGraphic: View {
    /// `LinkBadge.linked`: the line is drawn in the success tone and moves.
    let linked: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var phoneSize = 44.0

    var body: some View {
        let moving = linked && !reduceMotion
        HStack(spacing: ShellMetrics.grid * 3) {
            Image(systemName: "iphone")
            TimelineView(.animation(minimumInterval: nil, paused: !moving)) { context in
                // One dot every `step` points, moving one step a second toward the Android phone.
                let step: CGFloat = 10
                let second = CGFloat(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1))
                let phase: CGFloat = moving ? -second * step : 0
                LinkLine()
                    .stroke(linked ? ShellTheme.tone(.success) : ShellTheme.textTertiary,
                            style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [1, step - 1], dashPhase: phase))
                    // The dash phase moves the dots toward maxX: the Android phone's side in a left-to-right layout,
                    // and after this flip in a right-to-left one.
                    .flipsForRightToLeftLayoutDirection(true)
            }
            .frame(width: ShellMetrics.grid * 18, height: ShellMetrics.grid * 2)
            Image(systemName: "smartphone")
        }
        .font(.system(size: CGFloat(phoneSize), weight: .light))
        .foregroundStyle(ShellTheme.textSecondary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, ShellMetrics.grid * 2)
        .accessibilityHidden(true)
    }
}

/// A straight line across the middle of its frame.
private struct LinkLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

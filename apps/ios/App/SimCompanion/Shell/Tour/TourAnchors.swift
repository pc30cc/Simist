// Where the guided tour's anchors are (D17-UI-PLAN.md section 8, "Guided tour"; step U10). A view the tour points at
// marks itself with `.tourAnchor(_:in:)`, which keeps its frame in screen space up to date in `TourFrames` (the
// shell model's), and drops it when the view goes. The overlay (`TourOverlay`) reads the frame of the step's anchor
// and draws its spotlight there; an anchor without a frame (the tab bar's items, which SwiftUI does not measure; the
// link banner while the phones are linked; the sample phone's missing banner) gets a centred card instead.
//
// Frames are measured with `onGeometryChange` in the global space rather than with anchor preferences: the anchors sit
// inside each tab's NavigationStack and ScrollView, from which preferences do not reliably reach the shell root.
// A tab the TabView brings back keeps its views, so their geometry may not change and `onGeometryChange` need not
// call its action again: each mark keeps the last frame it measured and writes it back when it appears, after it was
// dropped on disappear (U10 review R3). A real change of geometry still writes the new frame through the action.

import Observation
import SimCompanionShell
import SwiftUI

/// The frames of the tour's anchors, in the global (screen) space.
@MainActor
@Observable
final class TourFrames {
    private(set) var frames: [TourAnchor: CGRect] = [:]

    func set(_ anchor: TourAnchor, _ frame: CGRect?) {
        // Every write notifies the overlay: only a changed frame is written.
        if frames[anchor] != frame { frames[anchor] = frame }
    }

    /// The anchor's frame, if it is on screen now.
    func frame(_ anchor: TourAnchor) -> CGRect? {
        guard let frame = frames[anchor], frame.width > 0, frame.height > 0 else { return nil }
        return frame
    }
}

private struct TourAnchorMark: ViewModifier {
    let anchor: TourAnchor
    let frames: TourFrames
    /// The last frame measured here; written back on appear.
    @State private var measured: CGRect?

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                measured = frame
                frames.set(anchor, frame)
            }
            .onAppear {
                if let measured { frames.set(anchor, measured) }
            }
            .onDisappear { frames.set(anchor, nil) }
            // Settings scrolls the step's anchor into view (`ScrollViewReader`).
            .id(anchor)
    }
}

extension View {
    /// Marks this view as the tour's [anchor].
    func tourAnchor(_ anchor: TourAnchor, in frames: TourFrames) -> some View {
        modifier(TourAnchorMark(anchor: anchor, frames: frames))
    }
}

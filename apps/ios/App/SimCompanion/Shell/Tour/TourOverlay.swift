// The guided tour on screen (D17-UI-PLAN.md section 8, "Guided tour"; step U10). Ten steps (`TourScript`), each over
// its own tab (`ShellModel.followTour`): a scrim with a spotlight round the step's anchor (`TourFrames`) and a card
// with the step's title and text, "n of 10", Skip and Next (Done on the last step). A step whose anchor has no frame
// on screen gets the card in the middle, without a spotlight. Taps on the scrim do nothing: the tour moves only with
// its buttons. In the sample phone the sample banner is drawn over the scrim, at the top as on the tabs, and its Exit
// works: it skips the tour, then leaves the sample phone (review HC2-4; COPY-RULES.md section 6: in every frame).
// scripts/check-shell-ui.sh (class banner) requires the banner on the spotlight.
//
// - VoiceOver: the spotlight is not used. The steps are a paged sheet (`TourPagedSheet`), which takes the focus; each
//   page is read as its title (a header) and text, swiping pages back and forth, with Skip and Next or Done. In the
//   sample phone the sheet carries the sample banner (U11).
// - Reduce Motion: the step cross-fades; otherwise the spotlight moves to the next anchor.
// - Right to left: the card and its buttons follow the layout direction; the spotlight follows the anchor's frame.
// The tour starts from Ready ("Take the tour"), from Settings ("Guided tour") and from Help ("Take the tour again");
// Done or Skip marks it seen for the process (`ShellModel.tourSeen`, memory only).

import SimCompanionShell
import SwiftUI

/// The tour over the tabs: the spotlight, or the paged sheet while VoiceOver runs.
struct TourPresenter: ViewModifier {
    let model: ShellModel
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    func body(content: Content) -> some View {
        content
            .overlay {
                if model.tour != nil && !voiceOver {
                    TourSpotlight(model: model)
                        .sheetSampleBanner(model) { model.skipTour() } // over the scrim too (HC2-4)
                        .shellReadCover(model.readScreens) // NF-3: the tab under the scrim is not on display
                }
            }
            .sheet(isPresented: Binding(get: { model.tour != nil && voiceOver },
                                        set: { shown in if !shown && model.tour != nil { model.skipTour() } })) {
                TourPagedSheet(model: model)
                    .shellReadCover(model.readScreens)
            }
    }
}

/// The scrim, the spotlight and the step's card.
private struct TourSpotlight: View {
    let model: ShellModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let progress = model.tour, let step = progress.step {
            GeometryReader { geometry in
                let bounds = CGRect(origin: .zero, size: geometry.size)
                let origin = geometry.frame(in: .global).origin
                let hole = spot(step, origin: origin, bounds: bounds)
                ZStack {
                    SpotlightScrim(hole: hole ?? CGRect(x: bounds.midX, y: bounds.midY, width: 0, height: 0),
                                   radius: ShellMetrics.cardRadius)
                        .fill(ShellTheme.tourScrim, style: FillStyle(eoFill: true))
                        .contentShape(Rectangle())
                        .onTapGesture {}
                        .accessibilityHidden(true)
                        .animation(reduceMotion ? nil : .spring(duration: 0.4), value: hole)
                    card(progress: progress, step: step, hole: hole, bounds: bounds)
                        .id(step.id)
                        .transition(.opacity)
                }
                .animation(.easeInOut(duration: 0.25), value: step.id)
            }
            .ignoresSafeArea()
            .transition(.opacity)
        }
    }

    /// The anchor's frame in the overlay, with room round it; nil when it has none or is off screen.
    private func spot(_ step: TourStep, origin: CGPoint, bounds: CGRect) -> CGRect? {
        guard let anchor = step.anchor, let frame = model.tourFrames.frame(anchor) else { return nil }
        let local = frame.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: -ShellMetrics.grid * 2,
                                                                         dy: -ShellMetrics.grid * 2)
        let visible = local.intersection(bounds)
        guard !visible.isNull, visible.height >= local.height / 2 else { return nil }
        return local
    }

    /// Below the spotlight when it is in the upper half, above it otherwise; in the middle without one.
    @ViewBuilder
    private func card(progress: TourProgress, step: TourStep, hole: CGRect?, bounds: CGRect) -> some View {
        let gap = ShellMetrics.grid * 4
        let card = TourCard(model: model, progress: progress, step: step)
            .padding(.horizontal, ShellMetrics.screenMargin)
        if let hole {
            if hole.midY < bounds.midY {
                VStack(spacing: 0) {
                    Color.clear.frame(height: hole.maxY + gap)
                    card
                    Spacer(minLength: 0)
                }
            } else {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    card
                    Color.clear.frame(height: max(0, bounds.height - hole.minY) + gap)
                }
            }
        } else {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                card
                Spacer(minLength: 0)
            }
        }
    }
}

/// The scrim with a rounded hole; the hole's frame animates (a zero-size hole in the middle when there is none).
private struct SpotlightScrim: Shape {
    var hole: CGRect
    let radius: CGFloat

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(hole.minX, hole.minY), AnimatablePair(hole.width, hole.height)) }
        set {
            hole = CGRect(x: newValue.first.first, y: newValue.first.second,
                          width: newValue.second.first, height: newValue.second.second)
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        if hole.width > 0 && hole.height > 0 {
            path.addRoundedRect(in: hole, cornerSize: CGSize(width: radius, height: radius), style: .continuous)
        }
        return path
    }
}

/// One step: "n of 10", the title, the text, Skip and Next or Done.
private struct TourCard: View {
    let model: ShellModel
    let progress: TourProgress
    let step: TourStep

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ShellMetrics.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: ShellMetrics.grid * 3) {
            TourStepText(progress: progress, step: step, outside: model.source.copiesOutsideApp)
            HStack(spacing: ShellMetrics.grid * 3) {
                if !progress.isLast {
                    Button {
                        model.skipTour()
                    } label: {
                        Text(shell: TourScript.skip)
                            .font(.shell(.headline))
                            .frame(minWidth: ShellMetrics.touchMin, minHeight: ShellMetrics.touchMin)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(ShellTheme.accent)
                }
                if let forward = progress.forward {
                    PrimaryGradientButton(title: forward) { model.advanceTour() }
                }
            }
        }
        .padding(ShellMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ShellTheme.cardSolid, in: shape)
        .overlay {
            shape.strokeBorder(ShellTheme.cardStroke(increasedContrast: true), lineWidth: CGFloat(ShellTokens.Card.strokeWidth))
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

/// "n of 10", the step's title (a header) and its text.
private struct TourStepText: View {
    let progress: TourProgress
    let step: TourStep
    /// What a D22 switch keeps outside the app: the copied-data step says so (`TourScript.body`).
    let outside: CopiesOutsideApp

    var body: some View {
        VStack(alignment: .leading, spacing: ShellMetrics.grid * 2) {
            if let position = progress.position {
                Text(verbatim: TourScript.progress.localizedFormat(position.number, position.of))
                    .font(.shell(.footnote, weight: .semibold))
                    .foregroundStyle(ShellTheme.textSecondary)
            }
            Text(shell: step.title)
                .font(.shellCardTitle)
                .foregroundStyle(ShellTheme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(shell: TourScript.body(step, outside: outside))
                .font(.shell(.body))
                .foregroundStyle(ShellTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The tour while VoiceOver runs: one page per step, paged by swiping, with Skip and Next or Done. The tab under the
/// sheet follows the page.
private struct TourPagedSheet: View {
    let model: ShellModel

    var body: some View {
        NavigationStack {
            if let progress = model.tour {
                VStack(spacing: ShellMetrics.grid * 4) {
                    TabView(selection: Binding(get: { progress.index ?? 0 }, set: { page(to: $0) })) {
                        ForEach(Array(TourScript.steps.enumerated()), id: \.offset) { index, step in
                            ScrollView {
                                TourStepText(progress: progressAt(index), step: step,
                                             outside: model.source.copiesOutsideApp)
                                    .padding(.horizontal, ShellMetrics.screenMargin)
                                    .padding(.top, ShellMetrics.grid * 4)
                            }
                            .tag(index)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .always))
                    if let forward = progress.forward {
                        PrimaryGradientButton(title: forward) { model.advanceTour() }
                            .padding(.horizontal, ShellMetrics.screenMargin)
                            .padding(.bottom, ShellMetrics.grid * 4)
                    }
                }
                .shellScreenBackground()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            model.skipTour()
                        } label: {
                            Text(shell: TourScript.skip)
                        }
                    }
                }
                // The sample phone's banner on this sheet too (U11): Exit skips the tour, then leaves the sample phone.
                .sheetSampleBanner(model) { model.skipTour() }
            }
        }
        .tint(ShellTheme.accent)
        .interactiveDismissDisabled()
    }

    /// The progress shown on page [index] (its own "n of 10").
    private func progressAt(_ index: Int) -> TourProgress {
        var p = TourProgress()
        for _ in 0..<index { p.advance() }
        return p
    }

    /// A swipe to page [target]: the tour moves there step by step (its tab follows).
    private func page(to target: Int) {
        guard let current = model.tour?.index, target != current else { return }
        if target > current {
            for _ in current..<target { model.advanceTour() }
        } else {
            for _ in target..<current { model.backTour() }
        }
    }
}

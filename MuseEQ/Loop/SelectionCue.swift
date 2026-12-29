import SwiftUI

/// When someone last pressed one of a view's own controls. A choice that changes without that was changed by the app,
/// or from somewhere else, and has to be pointed out.
@MainActor
final class LastPress {
    private var time = Date.distantPast

    func note(at now: Date = .now) { time = now }
    func isRecent(at now: Date = .now) -> Bool { now.timeIntervalSince(time) < 0.3 }
}

/// How selections move, everywhere in the app.
enum SelectionMotion {
    /// Above 1 slows everything down, to look at it closely.
    static let pace = 1.0

    /// For an outline that goes from the old choice to the new one.
    static func slide(isReduced: Bool) -> Animation { isReduced ? .easeInOut(duration: 0.2 * pace) : .snappy(duration: 0.35 * pace) }
}

/// Shows that something has just been chosen: rings spread from it while it swells a little. A choice nobody made here
/// gets two larger rings.
private struct SelectionCue<Outline: InsettableShape>: ViewModifier {
    private struct Chosen: Equatable {
        let isChosen: Bool
        let what: String
    }
    private struct Look {
        var scale = 1.0
        /// How far the ring has spread, in points.
        var spread = 0.0
        var strength = 0.0
    }

    let isChosen: Bool
    /// What the choice stands for. If that changes while it stays chosen, that is a change too.
    let what: String
    let color: Color
    let outline: Outline
    let isUnexpected: () -> Bool
    @Environment(\.accessibilityReduceMotion) private var isReduced
    @State private var changes = 0
    @State private var isStrong = false

    func body(content: Content) -> some View {
        let pace = SelectionMotion.pace, isStrong = isStrong
        // Without motion, it only lights up.
        let (spread, swell) = isReduced ? (0.0, 1.0) : isStrong ? (14.0, 1.07) : (6.0, 1.02)
        content
            .keyframeAnimator(initialValue: Look(), trigger: changes) { view, look in
                view
                    .background { outline.fill(color.opacity(look.strength * 0.4)) }
                    .overlay {
                        outline.inset(by: -look.spread).stroke(color, lineWidth: 3).opacity(look.strength).allowsHitTesting(false)
                    }
                    .scaleEffect(look.scale)
            } keyframes: { _ in
                // Waits until the outline has arrived.
                KeyframeTrack(\.strength) {
                    LinearKeyframe(0, duration: (isStrong ? 0.2 : 0.01) * pace)
                    LinearKeyframe(isStrong ? 1 : 0.7, duration: 0.05 * pace)
                    LinearKeyframe(0, duration: 0.45 * pace)
                    LinearKeyframe(isStrong ? 1 : 0, duration: 0.05 * pace)
                    LinearKeyframe(0, duration: 0.5 * pace)
                }
                KeyframeTrack(\.spread) {
                    LinearKeyframe(0, duration: (isStrong ? 0.2 : 0.01) * pace)
                    LinearKeyframe(spread, duration: 0.5 * pace, timingCurve: .easeOut)
                    MoveKeyframe(0)
                    LinearKeyframe(isStrong ? spread : 0, duration: 0.55 * pace, timingCurve: .easeOut)
                }
                KeyframeTrack(\.scale) {
                    LinearKeyframe(1, duration: (isStrong ? 0.2 : 0.01) * pace)
                    CubicKeyframe(swell, duration: 0.15 * pace)
                    CubicKeyframe(1, duration: 0.35 * pace)
                    CubicKeyframe(isStrong ? swell : 1, duration: 0.15 * pace)
                    CubicKeyframe(1, duration: 0.4 * pace)
                }
            }
            .zIndex(isChosen ? 1 : 0)
            .onChange(of: Chosen(isChosen: isChosen, what: what)) {
                guard isChosen else { return }
                self.isStrong = isUnexpected()
                changes += 1
            }
    }
}

extension View {
    /// Points out that this has become the chosen one, or now stands for something else.
    func selectionCue(
        _ isChosen: Bool, _ what: String = "", color: Color, in outline: some InsettableShape, isUnexpected: @escaping () -> Bool = { false }
    ) -> some View {
        modifier(SelectionCue(isChosen: isChosen, what: what, color: color, outline: outline, isUnexpected: isUnexpected))
    }
}

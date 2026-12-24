import SwiftUI

/// A short scale "pop" played when `trigger` flips to `true`.
///
/// Pair with `.sensoryFeedback(.success, trigger:)` at the call site for haptics.
private struct GoalCelebrationModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let trigger: Bool

    func body(content: Content) -> some View {
        content
            .phaseAnimator([false, true], trigger: trigger) { view, burst in
                view.scaleEffect(scale(burst: burst))
            } animation: { _ in
                reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.55)
            }
    }

    private func scale(burst: Bool) -> CGFloat {
        guard trigger, !reduceMotion, !LaunchConfiguration.isUITesting else { return 1 }
        return burst ? 1.05 : 1
    }
}

extension View {
    /// One-shot celebratory scale pop when `trigger` becomes true.
    func goalCelebration(trigger: Bool) -> some View {
        modifier(GoalCelebrationModifier(trigger: trigger))
    }
}

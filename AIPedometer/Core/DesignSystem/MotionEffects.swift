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

/// Transform only the artwork. The outer target keeps its original bounds during a press.
struct TactileButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.76 : 1) : 0.5)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

private struct ActionProgress: ViewModifier {
    let busy: Bool
    let status: String
    let showsStatus: Bool
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .opacity(busy && visible ? (showsStatus ? 0.25 : 0) : 1)
            .overlay {
                if busy && visible {
                    ProgressView {
                        if showsStatus { Text(status) }
                    }
                    .controlSize(.small)
                    .accessibilityLabel(status)
                    .allowsHitTesting(false)
                    .onAppear { AccessibilityNotification.Announcement(status).post() }
                }
            }
            .task(id: busy) {
                visible = false
                guard busy else { return }
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                visible = true
            }
    }
}

extension View {
    /// Keep the label in layout. The action owns exclusion from the first tap.
    func actionProgress(_ busy: Bool, status: String, showsStatus: Bool = false) -> some View {
        modifier(ActionProgress(busy: busy, status: status, showsStatus: showsStatus))
    }
}

struct SaveFailureNotice: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: DesignTokens.Spacing.xs) {
            Text(message)
                .multilineTextAlignment(.center)
            Button(L10n.localized("Try Again", comment: "Retry saving"), action: retry)
                .buttonStyle(.bordered)
        }
        .padding(DesignTokens.Spacing.sm)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
        .onAppear { AccessibilityNotification.Announcement(message).post() }
    }
}

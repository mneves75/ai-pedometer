import SwiftUI
import UIKit

/// Full-screen AI unavailable state with a valid SF Symbol medallion, clear explanation, and optional action.
struct AIUnavailableStateView: View {
    let reason: AIUnavailabilityReason
    @ScaledMetric(relativeTo: .title2) private var symbolSize = 30

    var body: some View {
        VStack(spacing: DesignTokens.Spacing.lg) {
            ZStack {
                Circle()
                    .fill(DesignTokens.Colors.accentSoft)
                    .frame(width: 72, height: 72)
                    .overlay {
                        Circle()
                            .strokeBorder(DesignTokens.Colors.accent.opacity(0.22), lineWidth: 1)
                    }

                Image(systemName: symbolName)
                    .font(.system(size: min(symbolSize, 42), weight: .semibold))
                    .foregroundStyle(DesignTokens.Colors.accent)
            }
            .accessibilityHidden(true)

            VStack(spacing: DesignTokens.Spacing.xs) {
                Text(L10n.localized("AI Features Unavailable", comment: "Title for AI unavailable state"))
                    .font(DesignTokens.Typography.title3.bold())
                    .multilineTextAlignment(.center)

                Text(reason.userFacingMessage)
                    .font(DesignTokens.Typography.subheadline)
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 320)

            if reason.hasAction {
                Button(reason.actionTitle) {
                    openSettings()
                }
                .glassButton()
                .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, DesignTokens.Spacing.lg)
        .padding(.vertical, DesignTokens.Spacing.xl)
    }

    private var symbolName: String {
        switch reason {
        case .deviceNotEligible:
            "iphone.slash"
        case .appleIntelligenceNotEnabled:
            "sparkles"
        case .modelNotReady:
            "hourglass"
        case .unknown:
            "exclamationmark.triangle"
        }
    }

    private func openSettings() {
        guard let settingsURL = URL(string: UIApplication.openSettingsURLString) else { return }
        // Not the environment's `openURL`: inside AI Coach that action is replaced by the
        // model-link policy, which only admits https links and would discard this URL.
        UIApplication.shared.open(settingsURL)
    }
}

#Preview {
    AIUnavailableStateView(reason: .deviceNotEligible)
}

import SwiftUI

/// Warning, message and an optional retry. The button drops under the message when the two do not
/// fit side by side, so neither is squeezed into a one-word column.
struct AIErrorRow: View {
    let message: String
    var onRetry: (() -> Void)?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DesignTokens.Spacing.sm) {
                warning
                Spacer(minLength: DesignTokens.Spacing.none)
                retryButton
            }
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                warning
                retryButton
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var warning: some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(DesignTokens.Colors.warning)
                .accessibilityHidden(true)

            Text(message)
                .font(DesignTokens.Typography.subheadline)
                .foregroundStyle(DesignTokens.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var retryButton: some View {
        if let onRetry {
            Button(L10n.localized("Try Again", comment: "Retry button"), action: onRetry)
                .glassSecondaryButton()
                .controlSize(.small)
        }
    }
}

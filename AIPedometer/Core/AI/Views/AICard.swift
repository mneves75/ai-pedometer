import SwiftUI

/// Chrome shared by the AI cards: a titled header, then the error, loading, loaded or empty state.
struct AICard<Value, Content: View>: View {
    struct Refresh {
        let label: String
        let hint: String
        let action: () -> Void
    }

    let title: String
    var symbol = "sparkles"
    let value: Value?
    let isLoading: Bool
    let error: AIServiceError?
    let loadingTitle: String
    let emptyTitle: String
    var refresh: Refresh?
    let onRetry: () -> Void
    @ViewBuilder let content: (Value) -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.smPlus) {
            header

            if let error {
                AIErrorRow(message: error.localizedDescription, onRetry: onRetry)
            } else if isLoading {
                loadingContent
            } else if let value {
                content(value)
            } else {
                Text(emptyTitle)
                    .font(DesignTokens.Typography.subheadline)
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(DesignTokens.Spacing.mdPlus)
        .calmCard()
        .motionAwareAnimation(DesignTokens.Animation.smooth, value: isLoading)
    }

    private var header: some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: symbol)
                .font(DesignTokens.Typography.subheadline.weight(.semibold))
                .foregroundStyle(DesignTokens.Colors.accent)
                .accessibilityHidden(true)

            Text(title)
                .font(DesignTokens.Typography.subheadline.weight(.semibold))
                .foregroundStyle(DesignTokens.Colors.textSecondary)

            Spacer()

            if let refresh, value != nil, !isLoading {
                Button(action: refresh.action) {
                    Image(systemName: "arrow.clockwise")
                        .font(DesignTokens.Typography.footnote.weight(.medium))
                        .foregroundStyle(DesignTokens.Colors.textSecondary)
                        .frame(width: DesignTokens.IconSize.touchTarget, height: DesignTokens.IconSize.touchTarget)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(refresh.label)
                .accessibilityHint(refresh.hint)
            }
        }
    }

    private var loadingContent: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.smPlus) {
            HStack(spacing: DesignTokens.Spacing.sm) {
                ProgressView()
                    .controlSize(.small)

                Text(loadingTitle)
                    .font(DesignTokens.Typography.subheadline)
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
            }

            RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.xs, style: .continuous)
                .fill(DesignTokens.Colors.textQuaternary.opacity(0.45))
                .frame(height: 14)
                .frame(maxWidth: 220)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .topLeading)
        .padding(.vertical, DesignTokens.Spacing.xs)
    }
}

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

/// "Show More" under an AI summary: the details and the AI disclaimer appear above the toggle.
struct AIDisclosure<Details: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isExpanded: Bool
    @ViewBuilder let details: () -> Details

    var body: some View {
        if isExpanded {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                Divider()
                details()
                AIDisclaimerText()
            }
            .transition(.opacity.combined(with: .move(edge: .top)))
        }

        Button {
            withAnimation(reduceMotion ? nil : DesignTokens.Animation.smooth) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Text(isExpanded
                    ? L10n.localized("Show Less", comment: "Collapse content button")
                    : L10n.localized("Show More", comment: "Expand content button"))
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .accessibilityHidden(true)
            }
            .font(DesignTokens.Typography.caption.weight(.semibold))
            .foregroundStyle(DesignTokens.Colors.textSecondary)
            .padding(.vertical, DesignTokens.Spacing.xs)
        }
        .buttonStyle(.plain)
    }
}

/// A tinted caption heading over one paragraph of AI text.
struct AIDetailSection: View {
    let title: String
    var symbol: String?
    var tint = DesignTokens.Colors.accent
    let text: String
    var textColor = DesignTokens.Colors.textSecondary

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                if let symbol {
                    Image(systemName: symbol)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .fontWeight(.semibold)
            }
            .font(DesignTokens.Typography.caption)
            .foregroundStyle(tint)

            Text(text)
                .font(DesignTokens.Typography.subheadline)
                .foregroundStyle(textColor)
        }
    }
}

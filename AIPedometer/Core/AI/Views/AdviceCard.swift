import SwiftUI

/// A fact the app worked out, and advice about it.
///
/// The fact is always there at once, and the app has advice of its own. With `ask`, the on-device model writes the
/// advice instead: its place is redacted until then, and a button asks for another. Give the card an `id` of what the
/// advice is about, so a new subject starts over.
struct AdviceCard: View {
    let title: String
    var symbol = "sparkles"
    var tint = DesignTokens.Colors.accent
    let fact: String
    var detail: String?
    let ownAdvice: String
    /// The fact is still being worked out. The card keeps its place, and the model is not asked yet.
    var isLoading = false
    /// Nil when only the app's own advice is available.
    let ask: ((_ insteadOf: String?) async -> String)?

    @State private var advice: String?
    @State private var rejected: [String] = []

    private var isAsking: Bool { ask != nil && advice == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            CardHeader(title: title, symbol: symbol, tint: tint) {
                if ask != nil { anotherButton }
            }

            Text(fact)
                .font(DesignTokens.Typography.callout.weight(.medium))
                .foregroundStyle(DesignTokens.Colors.textPrimary)

            if let detail {
                Text(detail)
                    .font(DesignTokens.Typography.subheadline)
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
            }

            // The model usually writes one or two lines. Two are reserved, so its answer moves nothing.
            ZStack(alignment: .topLeading) {
                Text(verbatim: "\n")
                    .accessibilityHidden(true)
                Text(advice ?? ownAdvice)
                    .redacted(reason: isAsking ? .placeholder : [])
                    .accessibilityHidden(isAsking)
            }
            .font(DesignTokens.Typography.subheadline)
            .foregroundStyle(DesignTokens.Colors.textSecondary)

            if ask != nil { AIDisclaimerText() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .redacted(reason: isLoading ? .placeholder : [])
        .accessibilityHidden(isLoading)
        .padding(DesignTokens.Spacing.mdPlus)
        .calmCard()
        .task(id: rejected.count) {
            guard !isLoading, let answer = await ask?(rejected.last), !Task.isCancelled else { return }
            advice = answer
        }
    }

    private var anotherButton: some View {
        Button {
            guard let current = advice else { return }
            rejected.append(current)
            advice = nil
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(DesignTokens.Typography.footnote.weight(.medium))
                .foregroundStyle(DesignTokens.Colors.textSecondary)
                .opacity(isAsking ? 0 : 1)
                .overlay {
                    if isAsking { ProgressView().controlSize(.small) }
                }
                .frame(width: DesignTokens.IconSize.touchTarget, height: DesignTokens.IconSize.touchTarget)
        }
        .buttonStyle(.plain)
        .disabled(isAsking)
        .accessibilityLabel(L10n.localized("Another suggestion", comment: "Button that asks the on-device model for other advice"))
    }
}

/// Symbol and title of a card, with room for one action.
struct CardHeader<Action: View>: View {
    let title: String
    let symbol: String
    var tint = DesignTokens.Colors.accent
    @ViewBuilder let action: () -> Action

    var body: some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(title)
                .foregroundStyle(DesignTokens.Colors.textSecondary)
            Spacer(minLength: DesignTokens.Spacing.none)
            action()
        }
        .font(DesignTokens.Typography.subheadline.weight(.semibold))
    }
}

#Preview("The app's own advice") {
    AdviceCard(
        title: "Your Day",
        fact: DailyStage.pastHalf.headline,
        ownAdvice: DailyStage.pastHalf.suggestion,
        ask: nil
    )
    .padding(DesignTokens.Spacing.md)
}

#Preview("Written by the model") {
    AdviceCard(
        title: "Your Day",
        fact: DailyStage.pastHalf.headline,
        ownAdvice: DailyStage.pastHalf.suggestion,
        ask: { _ in
            try? await Task.sleep(for: .seconds(2))
            return "Take the long way home after dinner."
        }
    )
    .padding(DesignTokens.Spacing.md)
}

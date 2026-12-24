import SwiftUI

/// Today's suggested workout, or the week a training plan is in.
struct WorkoutPlanCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let suggestion: WorkoutSuggestion
    let mode: ActivityTrackingMode
    let onStart: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
            CardHeader(title: L10n.localized("Today's Plan", comment: "Workout suggestion card header"), symbol: "calendar") {}

            IconLeadingStack(spacing: DesignTokens.Spacing.smPlus) {
                IconBadge(
                    systemName: suggestion.intent.symbol,
                    tint: suggestion.intent.tint,
                    size: DesignTokens.IconSize.lg,
                    font: DesignTokens.Typography.title3
                )
            } content: {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Text(suggestion.title)
                        .font(DesignTokens.Typography.headline)
                        .foregroundStyle(DesignTokens.Colors.textPrimary)

                    Text(suggestion.reason)
                        .font(DesignTokens.Typography.subheadline)
                        .foregroundStyle(DesignTokens.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            stats

            Button(action: onStart) {
                Label(L10n.localized("Start This Workout", comment: "Start workout button"), systemImage: "figure.walk")
                    .font(DesignTokens.Typography.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .glassSecondaryButton()
            .controlSize(.large)
        }
        .padding(DesignTokens.Spacing.mdPlus)
        .calmCard()
    }

    private var stats: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: DesignTokens.Spacing.sm))
            : AnyLayout(HStackLayout(spacing: DesignTokens.Spacing.sm))
        return layout {
            stat(symbol: mode.iconName, value: suggestion.target.formattedSteps, unit: mode.unitName)
            if mode == .steps {
                stat(
                    symbol: "clock",
                    value: Formatters.stepCountString(suggestion.walkingMinutes),
                    unit: L10n.localized("min", comment: "Minutes abbreviation")
                )
            }
        }
        .padding(.vertical, DesignTokens.Spacing.smPlus)
        .padding(.horizontal, DesignTokens.Spacing.sm)
        .background(
            DesignTokens.Colors.surfaceQuaternary.opacity(0.6),
            in: RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.md, style: .continuous)
        )
    }

    private func stat(symbol: String, value: String, unit: String) -> some View {
        VStack(spacing: DesignTokens.Spacing.xxs) {
            Image(systemName: symbol)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(DesignTokens.Colors.accent)
                .accessibilityHidden(true)
            Text(value)
                .font(DesignTokens.Typography.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(DesignTokens.Colors.textPrimary)
            Text(unit)
                .font(DesignTokens.Typography.caption2)
                .foregroundStyle(DesignTokens.Colors.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private extension WorkoutIntent {
    var symbol: String {
        switch self {
        case .maintain: "equal.circle.fill"
        case .build: "arrow.up.circle.fill"
        case .explore: "map.circle.fill"
        case .recover: "heart.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .maintain: DesignTokens.Colors.accent
        case .build: DesignTokens.Colors.orange
        case .explore: DesignTokens.Colors.green
        case .recover: DesignTokens.Colors.pink
        }
    }
}

#Preview {
    WorkoutPlanCard(
        suggestion: WorkoutSuggestion(today: 3_000, goal: 10_000, recent: nil, isWeekend: false),
        mode: .steps,
        onStart: {}
    )
    .padding(DesignTokens.Spacing.md)
}

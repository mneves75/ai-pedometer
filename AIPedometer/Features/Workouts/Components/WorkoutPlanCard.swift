import SwiftUI

/// Today's suggested workout, or the week a training plan is in.
struct WorkoutPlanCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let suggestion: WorkoutSuggestion
    let mode: ActivityTrackingMode
    var isStarting = false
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
                    .actionProgress(isStarting, status: L10n.localized("Starting", comment: "Workout start status"))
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
            stat(mode.iconName, suggestion.target.formattedSteps, mode.unitName)
            if mode == .steps {
                stat("clock", Formatters.stepCountString(suggestion.walkingMinutes), L10n.localized("min", comment: "Minutes abbreviation"))
            }
        }
        .padding(.vertical, DesignTokens.Spacing.smPlus)
        .padding(.horizontal, DesignTokens.Spacing.sm)
        .background(
            DesignTokens.Colors.surfaceQuaternary.opacity(0.6),
            in: RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.md, style: .continuous)
        )
    }

    private func stat(_ symbol: String, _ value: String, _ unit: String) -> some View {
        Label {
            Text(Localization.format("%@ %@", comment: "A count and its unit", value, unit))
        } icon: {
            Image(systemName: symbol).foregroundStyle(DesignTokens.Colors.accent)
        }
        .font(DesignTokens.Typography.subheadline.weight(.semibold).monospacedDigit())
        .foregroundStyle(DesignTokens.Colors.textPrimary)
        .frame(maxWidth: .infinity)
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

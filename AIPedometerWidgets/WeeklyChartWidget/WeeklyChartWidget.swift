import SwiftUI
import WidgetKit

struct WeeklyChartWidget: Widget {
    /// Placed widgets are saved under this name, so it never changes.
    let kind = "WeeklyChartWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StepTimelineProvider()) { entry in
            WidgetEntryView(entry: entry) { WeeklyChartContent(data: $0) }
        }
        .configurationDisplayName(L10n.localized("Weekly Steps", comment: "Widget display name and header for weekly steps summary"))
        .description(L10n.localized("Your recent step trend.", comment: "Widget description for weekly steps widget"))
        .supportedFamilies([.systemMedium])
    }
}

struct WeeklyChartContent: View {
    let data: SharedStepData

    private var maxSteps: Int {
        max(data.weeklySteps.max() ?? 1, 1)
    }

    private var weeklyTotal: Int {
        data.weeklySteps.reduce(0, +)
    }

    private var headerTitle: String {
        switch data.activityMode {
        case .steps: L10n.localized("Weekly Steps", comment: "Widget header for weekly steps summary")
        case .wheelchairPushes: L10n.localized("Weekly Pushes", comment: "Widget header for weekly wheelchair pushes summary")
        }
    }

    private var accessibilityTitle: String {
        switch data.activityMode {
        case .steps: L10n.localized("Weekly steps", comment: "Accessibility label for weekly steps widget")
        case .wheelchairPushes: L10n.localized("Weekly pushes", comment: "Accessibility label for weekly wheelchair pushes widget")
        }
    }

    private var accessibilitySummary: String {
        Localization.widgetWeeklySummary(
            today: data.todaySteps.formattedSteps,
            week: weeklyTotal.formattedSteps,
            streakDays: data.currentStreak,
            isWheelchair: data.activityMode == .wheelchairPushes
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.smPlus) {
            HStack {
                Text(headerTitle)
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer()
                Text(data.todaySteps.formattedSteps)
                    .font(DesignTokens.Typography.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(DesignTokens.Colors.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .widgetAccentable()
            }

            HStack(alignment: .bottom, spacing: DesignTokens.Spacing.xsPlus) {
                ForEach(data.weeklySteps.enumerated(), id: \.offset) { index, value in
                    Capsule()
                        .fill(index == data.weeklySteps.count - 1 ? DesignTokens.Colors.mint : DesignTokens.Colors.mint.opacity(0.4))
                        .frame(maxWidth: 16)
                        .frame(height: max(8, CGFloat(value) / CGFloat(maxSteps) * 70))
                        .frame(maxWidth: .infinity)
                        .widgetAccentable()
                }
            }
            .frame(height: 74)
            .frame(maxWidth: .infinity, alignment: .bottom)

            Text(
                Localization.widgetStreakLabel(data.currentStreak)
            )
                .font(DesignTokens.Typography.caption2.monospacedDigit())
                .foregroundStyle(DesignTokens.Colors.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(DesignTokens.Spacing.md)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(accessibilitySummary)
    }
}

#Preview(as: .systemMedium) {
    WeeklyChartWidget()
} timeline: {
    WidgetStepEntry(date: .now, data: WidgetDataLoader.placeholderData())
}

import SwiftUI

struct AIInsightCard: View {
    let insight: DailyInsight?
    let isLoading: Bool
    let error: AIServiceError?
    var onRefresh: () -> Void
    var onRetry: () -> Void

    @State private var isExpanded = false

    /// Never read: drawn redacted while the insight generates. The lengths match a typical answer.
    private static let placeholder = DailyInsight(
        greeting: "A short greeting for today.",
        highlight: "A factual observation about today's progress, usually about two lines long.",
        suggestion: "One actionable suggestion, about a sentence and a half long on a phone.",
        encouragement: "An encouraging closing statement of similar length."
    )

    var body: some View {
        AICard(
            title: L10n.localized("AI Insight", comment: "AI insight card header"),
            value: insight,
            placeholder: Self.placeholder,
            isLoading: isLoading,
            error: error,
            loadingTitle: L10n.localized("Generating insight...", comment: "AI insight loading state"),
            emptyTitle: L10n.localized("No insight available yet", comment: "AI insight empty state"),
            refresh: .init(
                label: L10n.localized("Refresh AI insight", comment: "Accessibility label for AI insight refresh button"),
                hint: L10n.localized("Generates a new daily insight", comment: "Accessibility hint for AI insight refresh button"),
                action: onRefresh
            ),
            onRetry: onRetry
        ) { insight in
            Text(insight.highlight)
                .font(DesignTokens.Typography.callout.weight(.medium))
                .foregroundStyle(DesignTokens.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            AIDisclosure(isExpanded: $isExpanded) {
                Text(insight.greeting)
                    .font(DesignTokens.Typography.subheadline)
                    .foregroundStyle(DesignTokens.Colors.textSecondary)

                AIDetailSection(
                    title: L10n.localized("Suggestion", comment: "AI suggestion section header"),
                    symbol: "lightbulb.fill",
                    text: insight.suggestion
                )
                AIDetailSection(
                    title: L10n.localized("Keep Going", comment: "AI encouragement section header"),
                    symbol: "flame.fill",
                    tint: DesignTokens.Colors.orange,
                    text: insight.encouragement
                )
            }
        }
    }
}

struct WeeklyTrendCard: View {
    let analysis: WeeklyTrendAnalysis?
    let isLoading: Bool
    let error: AIServiceError?
    var onRetry: () -> Void

    @State private var isExpanded = false

    /// Never read: drawn redacted while the analysis generates.
    private static let placeholder = WeeklyTrendAnalysis(
        summary: "A summary of the week's activity in one or two sentences of text.",
        trend: .stable,
        observation: "A specific observation about the patterns noticed this week.",
        recommendation: "An actionable recommendation for next week."
    )

    var body: some View {
        AICard(
            title: L10n.localized("Weekly Trend", comment: "Weekly trend card header"),
            symbol: "chart.line.uptrend.xyaxis",
            value: analysis,
            placeholder: Self.placeholder,
            isLoading: isLoading,
            error: error,
            loadingTitle: L10n.localized("Analyzing week...", comment: "Weekly trend loading state"),
            emptyTitle: L10n.localized("No insight available yet", comment: "AI insight empty state"),
            onRetry: onRetry
        ) { analysis in
            IconLeadingStack {
                trendIcon(for: analysis.trend)
                    .font(DesignTokens.Typography.title3)
                    .accessibilityHidden(true)
            } content: {
                Text(analysis.summary)
                    .font(DesignTokens.Typography.callout.weight(.medium))
                    .foregroundStyle(DesignTokens.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            AIDisclosure(isExpanded: $isExpanded) {
                AIDetailSection(
                    title: L10n.localized("Observation", comment: "Weekly trend observation section"),
                    tint: DesignTokens.Colors.textSecondary,
                    text: analysis.observation,
                    textColor: DesignTokens.Colors.textPrimary
                )
                if !analysis.recommendation.isEmpty {
                    AIDetailSection(
                        title: L10n.localized("Recommendation", comment: "Weekly trend recommendation section"),
                        text: analysis.recommendation
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func trendIcon(for trend: TrendDirection) -> some View {
        switch trend {
        case .increasing:
            Image(systemName: "arrow.up.right.circle.fill")
                .foregroundStyle(DesignTokens.Colors.success)
        case .decreasing:
            Image(systemName: "arrow.down.right.circle.fill")
                .foregroundStyle(DesignTokens.Colors.warning)
        case .stable:
            Image(systemName: "arrow.right.circle.fill")
                .foregroundStyle(DesignTokens.Colors.accent)
        }
    }
}

#Preview("With Insight") {
    AIInsightCard(
        insight: DailyInsight(
            greeting: "Great progress today!",
            highlight: "You've walked 8,500 steps - that's 85% of your goal!",
            suggestion: "A quick 15-minute walk would help you reach your goal.",
            encouragement: "You're building great habits. Keep it up!"
        ),
        isLoading: false,
        error: nil,
        onRefresh: {},
        onRetry: {}
    )
    .padding(DesignTokens.Spacing.md)
}

#Preview("Weekly Trend") {
    WeeklyTrendCard(
        analysis: WeeklyTrendAnalysis(
            summary: "Your activity increased 12% compared to last week.",
            trend: .increasing,
            observation: "You're most active on Tuesdays and Thursdays.",
            recommendation: "Try to maintain this momentum through the weekend."
        ),
        isLoading: false,
        error: nil,
        onRetry: {}
    )
    .padding(DesignTokens.Spacing.md)
}

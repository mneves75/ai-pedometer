#if os(watchOS)
import SwiftUI

struct StepSummaryWatchView: View {
    let steps: Int
    let goal: Int
    let streak: Int
    let activityMode: ActivityTrackingMode
    /// Nil hides the distance, which is only estimated in steps mode.
    let distanceText: String?

    private var progress: Double {
        goal > 0 ? min(Double(steps) / Double(goal), 1.0) : 0
    }

    private var progressAccessibilityValue: String {
        activityMode.progressAccessibilityValue(count: steps, goal: goal, percent: Int((progress * 100).rounded()))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: DesignTokens.Spacing.smPlus) {
                ZStack {
                    Circle()
                        .stroke(DesignTokens.Colors.inverseStroke, lineWidth: 10)

                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(
                            AngularGradient(colors: [DesignTokens.Colors.mint, DesignTokens.Colors.cyan], center: .center),
                            style: StrokeStyle(lineWidth: 10, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))

                    VStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(steps.formattedSteps)
                            .font(DesignTokens.Typography.title2Rounded)
                            .bold()
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        Text(activityMode.unitName)
                            .font(DesignTokens.Typography.caption2)
                            .foregroundStyle(DesignTokens.Colors.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                }
                .frame(maxWidth: 132)
                .aspectRatio(1, contentMode: .fit)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L10n.localized("Daily goal progress", comment: "Accessibility label for watch daily progress ring"))
                .accessibilityValue(progressAccessibilityValue)

                HStack {
                    if let distanceText {
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                            Label(L10n.localized("Distance", comment: "Watch distance label"), systemImage: activityMode.iconName)
                                .font(DesignTokens.Typography.caption2)
                                .foregroundStyle(DesignTokens.Colors.textSecondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                            Text(distanceText)
                                .font(DesignTokens.Typography.caption.monospacedDigit().weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        .accessibilityElement(children: .combine)

                        Spacer(minLength: DesignTokens.Spacing.sm)
                    }

                    VStack(alignment: distanceText == nil ? .center : .trailing, spacing: DesignTokens.Spacing.xxs) {
                        Label(L10n.localized("Streak", comment: "Watch streak label"), systemImage: "flame.fill")
                            .font(DesignTokens.Typography.caption2)
                            .foregroundStyle(DesignTokens.Colors.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Text(Localization.streakDays(streak))
                            .font(DesignTokens.Typography.caption.monospacedDigit().weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: distanceText == nil ? .infinity : nil)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(DesignTokens.Spacing.md)
        }
        .containerBackground(DesignTokens.Colors.accent.opacity(0.08).gradient, for: .navigation)
    }
}

#Preview {
    StepSummaryWatchView(steps: 6540, goal: 10_000, streak: 12, activityMode: .steps, distanceText: "4.2 km")
}

#Preview("Wheelchair pushes") {
    StepSummaryWatchView(steps: 1_240, goal: 2_000, streak: 4, activityMode: .wheelchairPushes, distanceText: nil)
}
#endif

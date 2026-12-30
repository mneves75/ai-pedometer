import SwiftUI

/// The daily goal, large, with four one-tap goals and a slider. Onboarding and Settings share it.
struct GoalPicker: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var valueSize = DesignTokens.FontSize.lg
    @Binding var goal: Double
    let unitName: String

    static let range: ClosedRange<Double> = 1_000...30_000
    static let step: Double = 500
    /// On the slider's grid, so choosing one and then dragging lands on the same values.
    static let presets = [5_000, 7_500, 10_000, 12_500]

    var body: some View {
        VStack(spacing: DesignTokens.Spacing.lg) {
            VStack(spacing: DesignTokens.Spacing.xxs) {
                Text(Int(goal).formattedSteps)
                    .font(.system(size: valueSize, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(DesignTokens.Colors.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    // Rolls after a tap on a preset. Follows the finger on the slider.
                    .contentTransition(.numericText(value: goal))

                Text(Localization.format("%@ per day", comment: "Label in goal editor showing unit per day", unitName))
                    .font(DesignTokens.Typography.subheadline.weight(.medium))
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
            }
            // The slider reads the same value.
            .accessibilityHidden(true)

            VStack(spacing: DesignTokens.Spacing.sm) {
                HStack(spacing: DesignTokens.Spacing.sm) { buttons(for: Self.presets.prefix(2)) }
                HStack(spacing: DesignTokens.Spacing.sm) { buttons(for: Self.presets.suffix(2)) }
            }
            .glassContainer(spacing: DesignTokens.Spacing.sm)

            Slider(value: $goal, in: Self.range, step: Self.step)
                .tint(DesignTokens.Colors.accent)
                .accessibilityIdentifier(A11yID.GoalPicker.slider)
                .accessibilityLabel(
                    Localization.format("Daily %@ goal", comment: "Accessibility label for daily goal slider with unit", unitName)
                )
                .accessibilityValue(spoken(Int(goal)))
        }
        .padding(DesignTokens.Spacing.lg)
        .calmCard()
    }

    private func buttons(for goals: ArraySlice<Int>) -> some View {
        ForEach(goals, id: \.self) { preset in
            let isSelected = Int(goal) == preset
            Button {
                HapticService.shared.tap()
                withAnimation(reduceMotion ? nil : DesignTokens.Animation.snappy) { goal = Double(preset) }
            } label: {
                Text(preset.formattedSteps)
                    .font(DesignTokens.Typography.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? DesignTokens.Colors.onAccent : DesignTokens.Colors.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, minHeight: DesignTokens.TouchTarget.minimum)
                    .padding(.horizontal, DesignTokens.Spacing.xs)
                    .selectableGlassCapsule(isSelected: isSelected)
            }
            .buttonStyle(TactileButtonStyle())
            .accessibilityIdentifier(A11yID.GoalPicker.preset(preset))
            .accessibilityLabel(spoken(preset))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }

    private func spoken(_ goal: Int) -> String {
        Localization.format("%@ %@", comment: "Accessibility value showing current goal and unit", goal.formattedSteps, unitName)
    }
}

#Preview {
    @Previewable @State var goal = 10_000.0
    GoalPicker(goal: $goal, unitName: ActivityTrackingMode.steps.unitName)
        .padding(DesignTokens.Spacing.mdPlus)
}

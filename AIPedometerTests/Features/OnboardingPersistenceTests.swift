import Testing

@testable import AIPedometer

@MainActor
struct OnboardingPersistenceTests {
    @Test("Goal presets sit on the slider grid and include the default goal")
    func goalPresetsMatchTheSlider() {
        let range = GoalPicker.range
        #expect(GoalPicker.presets == GoalPicker.presets.sorted())
        for value in GoalPicker.presets {
            #expect(range.contains(Double(value)))
            #expect((Double(value) - range.lowerBound).truncatingRemainder(dividingBy: GoalPicker.step) == 0)
        }
        #expect(GoalPicker.presets.contains(AppConstants.defaultDailyGoal))
    }
}

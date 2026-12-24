import Foundation

extension [DailyStepSummary] {
    /// The same-length window ending on `currentDate`'s day, or `nil` when it already does. Days that fell
    /// out are dropped and new ones start empty. A window ending after `currentDate` (the clock went back)
    /// is discarded.
    func rolled(to currentDate: Date, goal: Int, calculator: DailyStepCalculator) -> [DailyStepSummary]? {
        guard let latestDate = map(\.date).max() else { return nil }
        let daysElapsed = calculator.calendarDaysBetween(from: latestDate, to: currentDate)
        guard daysElapsed != 0 else { return nil }
        guard daysElapsed > 0 else { return [] }
        let currentDayStart = calculator.startOfDay(for: currentDate)
        var rolled = daysElapsed >= count ? [] : Array(sorted { $0.date < $1.date }.dropFirst(daysElapsed))
        for offset in stride(from: count - rolled.count - 1, through: 0, by: -1) {
            rolled.append(
                DailyStepSummary(
                    date: calculator.addingDays(-offset, to: currentDayStart) ?? currentDayStart,
                    steps: 0,
                    distance: 0,
                    floors: 0,
                    calories: 0,
                    goal: goal
                )
            )
        }
        return rolled
    }
}

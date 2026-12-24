import Foundation

/// The finished days before today. Today is still being counted, so comparing it with whole days would read as a
/// drop every morning.
///
/// Code owns every number and the trend. The on-device model only describes them.
struct RecentActivity: Equatable, Sendable {
    /// Oldest first.
    let days: [DailyStepSummary]
    let unitName: String

    var total: Int { days.reduce(0) { $0 + $1.steps } }
    var average: Int { days.isEmpty ? 0 : total / days.count }
    var goalDays: Int { days.count { $0.goalMet } }
    var bestDay: DailyStepSummary? { days.max { $0.steps < $1.steps } }
    var lowestDay: DailyStepSummary? { days.min { $0.steps < $1.steps } }

    /// The later half of the days against the earlier half. Differences up to 10% count as stable.
    var trend: TrendDirection {
        let half = days.count / 2
        let earlier = days.prefix(half).reduce(0) { $0 + $1.steps }
        let later = days.suffix(half).reduce(0) { $0 + $1.steps }
        if later * 10 > earlier * 11 { return .increasing }
        if later * 10 < earlier * 9 { return .decreasing }
        return .stable
    }

    /// Nil when there is nothing to describe: Health sync is off, or Health returned no activity for those days.
    @MainActor
    static func load(
        days: Int = 7,
        from health: any HealthKitServiceProtocol,
        goals: any GoalServiceProtocol,
        userDefaults: UserDefaults = .standard,
        now: Date = .now
    ) async throws -> RecentActivity? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        guard HealthKitSyncSettings.isEnabled(userDefaults: userDefaults),
              let firstDay = calendar.date(byAdding: .day, value: -days, to: today) else { return nil }
        let settings = ActivitySettings.current(userDefaults: userDefaults)
        let currentGoal = goals.currentGoal
        let summaries = try await health.fetchDailySummaries(
            from: firstDay,
            to: today.addingTimeInterval(-1),
            activityMode: settings.activityMode,
            distanceMode: settings.distanceMode,
            manualStepLength: settings.manualStepLength,
            dailyGoal: currentGoal
        )
        let recent = RecentActivity(
            days: summaries
                .map { goals.applyingHistoricalGoal(to: $0, fallback: currentGoal) }
                .sorted { $0.date < $1.date },
            unitName: settings.activityMode.unitName
        )
        return recent.total > 0 ? recent : nil
    }
}

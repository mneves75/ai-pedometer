import Foundation

enum ActivityTrend: Sendable {
    case increasing
    case decreasing
    case stable
}

/// The finished days before today. Today is still being counted, so comparing it with whole days would read as a
/// drop every morning.
///
/// Code owns every number and the trend. The on-device model only adds advice.
struct RecentActivity: Equatable, Sendable {
    /// Oldest first.
    let days: [DailyStepSummary]
    let mode: ActivityTrackingMode

    /// Nil when those days hold no activity, so there is nothing to describe.
    init?(_ summaries: [DailyStepSummary], mode: ActivityTrackingMode, now: Date = .now) {
        let today = Calendar.current.startOfDay(for: now)
        days = summaries.filter { $0.date < today }.sorted { $0.date < $1.date }
        self.mode = mode
        guard total > 0 else { return nil }
    }

    var total: Int { days.reduce(0) { $0 + $1.steps } }
    var average: Int { total / days.count }
    var goalDays: Int { days.count { $0.goalMet } }

    /// The later half of the days against the earlier half. Differences up to 10% count as stable.
    var trend: ActivityTrend {
        let half = days.count / 2
        let earlier = days.prefix(half).reduce(0) { $0 + $1.steps }
        let later = days.suffix(half).reduce(0) { $0 + $1.steps }
        if later * 10 > earlier * 11 { return .increasing }
        if later * 10 < earlier * 9 { return .decreasing }
        return .stable
    }

    /// Nil without activity on those days, or when Health sync is off.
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
        return RecentActivity(
            summaries.map { goals.applyingHistoricalGoal(to: $0, fallback: currentGoal) },
            mode: settings.activityMode,
            now: now
        )
    }
}

// MARK: - Words

@MainActor extension RecentActivity {
    var summary: String {
        switch trend {
        case .increasing:
            Localization.format(
                "You are improving this week with %d%% goal consistency.",
                comment: "Weekly summary when activity is increasing",
                goalDays * 100 / days.count
            )
        case .decreasing:
            Localization.format(
                "Your activity dropped this week, but you still logged %@ %@.",
                comment: "Weekly summary when activity is decreasing",
                total.formattedSteps,
                mode.unitName
            )
        case .stable:
            Localization.format(
                "Your routine stayed stable with an average of %@ %@ per day.",
                comment: "Weekly summary when activity is stable",
                average.formattedSteps,
                mode.unitName
            )
        }
    }

    var strongestDay: String? {
        days.max { $0.steps < $1.steps }.map { day in
            Localization.format(
                "Your strongest day was %@ with %@ %@.",
                comment: "Weekly summary: date, count and unit of the best day",
                day.dateString,
                day.steps.formattedSteps,
                mode.unitName
            )
        }
    }

    /// The app's own recommendation, for when the on-device model has none.
    var recommendation: String {
        switch trend {
        case .increasing:
            L10n.localized(
                "Keep this pace and repeat your best-day routine on one lower-activity day next week.",
                comment: "Weekly recommendation when activity is increasing"
            )
        case .decreasing:
            L10n.localized(
                "Pick two days next week to match your average and recover consistency gradually.",
                comment: "Weekly recommendation when activity is decreasing"
            )
        case .stable:
            L10n.localized(
                "Choose one day next week to target about 10% above your current average.",
                comment: "Weekly recommendation when activity is stable"
            )
        }
    }

    /// For the model's prompts. No numbers, because the model repeats them wrongly.
    var prompt: String {
        let goal = switch goalDays * 2 {
        case 0: "did not reach their daily goal"
        case ..<days.count: "reached their daily goal on some days"
        default: "reached their daily goal on most days"
        }
        let movement = switch trend {
        case .increasing: "moved more than before"
        case .decreasing: "moved less than before"
        case .stable: "moved about as much as before"
        }
        return "Last week they \(goal) and \(movement)."
    }
}

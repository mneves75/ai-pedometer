import Foundation

/// What a training plan works toward. `TrainingPlanRecord.primaryGoal` stores the raw value.
enum TrainingGoal: String, Sendable, CaseIterable {
    case startWalking = "start_walking"
    case reach10k = "reach_10k"
    case improveConsistency = "improve_consistency"
    case buildEndurance = "build_endurance"
    case weightManagement = "weight_management"

    var displayName: String {
        switch self {
        case .startWalking:
            L10n.localized("Start Walking Regularly", comment: "Training goal")
        case .reach10k:
            L10n.localized("Reach 10,000 Steps Daily", comment: "Training goal")
        case .improveConsistency:
            L10n.localized("Improve Consistency", comment: "Training goal")
        case .buildEndurance:
            L10n.localized("Build Endurance", comment: "Training goal")
        case .weightManagement:
            L10n.localized("Support Weight Goals", comment: "Training goal")
        }
    }

    var description: String {
        switch self {
        case .startWalking:
            L10n.localized("Perfect for beginners looking to establish a daily walking habit", comment: "Training goal description")
        case .reach10k:
            L10n.localized("Progressively increase your daily steps to reach the 10K milestone", comment: "Training goal description")
        case .improveConsistency:
            L10n.localized("Focus on meeting your goals more days per week", comment: "Training goal description")
        case .buildEndurance:
            L10n.localized("Increase walking duration and intensity over time", comment: "Training goal description")
        case .weightManagement:
            L10n.localized("Structured plan to support your weight management journey", comment: "Training goal description")
        }
    }

    /// Daily targets for four weeks, from about where the user is now to what the goal asks for.
    func dailyTargets(level: FitnessLevel, recentAverage: Int?, dailyGoal: Int) -> [Int] {
        let limits = 1_500...50_000
        let now = (recentAverage ?? level.typicalAverage).clamped(to: limits)
        let goal = dailyGoal.clamped(to: limits)
        let wanted = switch self {
        case .startWalking: max(4_000, now + 1_000)
        case .reach10k: max(10_000, goal)
        case .improveConsistency: max(now, goal * 85 / 100)
        case .buildEndurance: max(now + 2_000, goal)
        case .weightManagement: max(now + 1_500, goal * 90 / 100)
        }
        let last = max(3_000, wanted + level.extraSteps).clamped(to: limits)
        let first = min(last, now * level.startPercent / 100)
        return (0..<4).map { (first + (last - first) * $0 / 3).clamped(to: limits).roundedTo250 }
    }
}

enum FitnessLevel: Sendable, CaseIterable {
    case beginner
    case intermediate
    case advanced

    var displayName: String {
        switch self {
        case .beginner:
            L10n.localized("Beginner", comment: "Fitness level")
        case .intermediate:
            L10n.localized("Intermediate", comment: "Fitness level")
        case .advanced:
            L10n.localized("Advanced", comment: "Fitness level")
        }
    }

    var description: String {
        switch self {
        case .beginner:
            L10n.localized("New to regular exercise or returning after a break", comment: "Fitness level description")
        case .intermediate:
            L10n.localized("Currently active but looking to improve", comment: "Fitness level description")
        case .advanced:
            L10n.localized("Regularly active, ready for a challenge", comment: "Fitness level description")
        }
    }

    /// Steps a day, for when the app knows no recent activity.
    fileprivate var typicalAverage: Int {
        switch self {
        case .beginner: 3_500
        case .intermediate: 6_000
        case .advanced: 8_000
        }
    }

    /// Where the first week starts, as a share of the recent average.
    fileprivate var startPercent: Int {
        switch self {
        case .beginner: 90
        case .intermediate: 100
        case .advanced: 108
        }
    }

    /// Added to what the goal asks for by the last week.
    fileprivate var extraSteps: Int {
        switch self {
        case .beginner: -500
        case .intermediate: 0
        case .advanced: 1_000
        }
    }
}

private extension Int {
    func clamped(to limits: ClosedRange<Int>) -> Int {
        Swift.min(Swift.max(self, limits.lowerBound), limits.upperBound)
    }
}

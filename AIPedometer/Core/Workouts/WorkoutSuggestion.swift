import Foundation

enum WorkoutIntent: Sendable {
    case maintain
    case build
    case explore
    case recover

    var title: String {
        switch self {
        case .maintain:
            L10n.localized("Maintain", comment: "Workout intent - maintain current fitness")
        case .build:
            L10n.localized("Build", comment: "Workout intent - push for improvement")
        case .explore:
            L10n.localized("Explore", comment: "Workout intent - try new activities")
        case .recover:
            L10n.localized("Recover", comment: "Workout intent - light restorative")
        }
    }

    var reason: String {
        switch self {
        case .maintain:
            L10n.localized("A steady session at a comfortable pace keeps your routine going.", comment: "Why today's workout suggestion is a steady one")
        case .build:
            L10n.localized("Your recent average is below your goal. A longer session helps close the gap.", comment: "Why today's workout suggestion is a longer one")
        case .explore:
            L10n.localized("It's the weekend, a good time to try a new route.", comment: "Why today's workout suggestion is a new route")
        case .recover:
            L10n.localized("Your goal is in good shape. Keep today's session easy.", comment: "Why today's workout suggestion is an easy one")
        }
    }
}

/// A workout to start today. Plain rules over the user's own numbers, so the same day always gets the same answer.
struct WorkoutSuggestion: Equatable, Sendable {
    let intent: WorkoutIntent
    let title: String
    let reason: String
    /// Steps or wheelchair pushes.
    let target: Int

    init(today: Int, goal: Int, recent: RecentActivity?, isWeekend: Bool) {
        intent = if today >= goal || (recent?.goalDays ?? 0) >= 5 {
            .recover
        } else if let recent, recent.average < goal * 3 / 4 {
            .build
        } else if isWeekend {
            .explore
        } else {
            .maintain
        }
        title = intent.title
        reason = intent.reason
        let wanted = switch intent {
        case .recover: goal / 5
        case .maintain: min(goal / 3, goal - today)
        case .explore, .build: min(goal / 2, goal - today)
        }
        target = min(max(wanted, 1_500), goal, 30_000).roundedTo250
    }

    /// The week a training plan is in, or nil when it has no targets.
    init?(_ plan: TrainingPlanRecord) {
        guard let week = plan.currentWeekTarget else { return nil }
        intent = switch TrainingGoal(rawValue: plan.primaryGoal) {
        case .startWalking, .improveConsistency, nil: .maintain
        case .buildEndurance, .reach10k: .build
        case .weightManagement: .explore
        }
        title = plan.name
        reason = week.focusTip
        target = week.dailyStepTarget
    }

    /// At a brisk pace, about 110 steps a minute. Pushes have no typical pace to work it out from.
    var walkingMinutes: Int { max(target / 110, 15) }
}

extension Int {
    var roundedTo250: Int { (self + 125) / 250 * 250 }
}

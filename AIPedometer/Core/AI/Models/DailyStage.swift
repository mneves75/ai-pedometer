import Foundation

/// How far along today's goal is, in the only detail the Dashboard's sentence and the model's prompt need. The exact
/// count changes with every step; the stage changes a few times a day.
enum DailyStage: Sendable, CaseIterable {
    case notStarted
    case started
    case pastQuarter
    case pastHalf
    case reached

    init(count: Int, goal: Int) {
        self = switch count {
        case ...0: .notStarted
        case goal...: .reached
        case (goal / 2)...: .pastHalf
        case (goal / 4)...: .pastQuarter
        default: .started
        }
    }

    var headline: String {
        switch self {
        case .notStarted:
            L10n.localized("Nothing recorded yet today.", comment: "Dashboard sentence before any activity today")
        case .started:
            L10n.localized("Today's activity is under way.", comment: "Dashboard sentence below a quarter of the daily goal")
        case .pastQuarter:
            L10n.localized("You're past a quarter of today's goal.", comment: "Dashboard sentence")
        case .pastHalf:
            L10n.localized("You're past halfway to today's goal.", comment: "Dashboard sentence")
        case .reached:
            L10n.localized("You reached today's goal.", comment: "Dashboard sentence")
        }
    }

    /// The app's own suggestion, for when the on-device model has none.
    var suggestion: String {
        switch self {
        case .notStarted:
            L10n.localized("Start with a few minutes of activity and build from there.", comment: "Dashboard suggestion before any activity today")
        case .started, .pastQuarter, .pastHalf:
            L10n.localized("One more short session today would bring you closer.", comment: "Dashboard suggestion while the daily goal is not reached")
        case .reached:
            L10n.localized("Enjoy the rest of the day at your own pace.", comment: "Dashboard suggestion once the daily goal is reached")
        }
    }

    /// For the model's prompt.
    var prompt: String {
        switch self {
        case .notStarted:
            "Nothing is recorded yet today. Suggest one short, easy activity to start with."
        case .started, .pastQuarter:
            "They have started on today's activity goal. Suggest one easy way to add a little more today."
        case .pastHalf:
            "They are more than halfway to today's activity goal. Suggest one easy way to get closer to it today."
        case .reached:
            "They already reached today's activity goal. Suggest one pleasant thing to do with the rest of the day."
        }
    }
}

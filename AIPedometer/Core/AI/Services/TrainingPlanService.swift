import Foundation
import FoundationModels
import Observation
import SwiftData

@Generable
struct PlanWords: Sendable {
    @Guide(description: "One or two sentences that introduce the plan")
    let summary: String

    @Guide(description: "One practical tip for each week, in order", .count(4))
    let tips: [String]

    /// Nil when any part does not fit the plan's screen.
    var usable: PlanWords? {
        let tips = tips.compactMap { $0.modelText(upTo: 160) }
        guard let summary = summary.modelText(upTo: 280), tips.count == 4 else { return nil }
        return PlanWords(summary: summary, tips: tips)
    }
}

@MainActor
@Observable
final class TrainingPlanService {
    @ObservationIgnored private let ai: any FoundationModelsServiceProtocol
    @ObservationIgnored private let health: any HealthKitServiceProtocol
    @ObservationIgnored private let goals: any GoalServiceProtocol
    @ObservationIgnored private let modelContext: ModelContext
    @ObservationIgnored private let save: @MainActor (ModelContext) throws -> Void
    @ObservationIgnored private let userDefaults: UserDefaults

    private(set) var isCreating = false

    init(
        ai: any FoundationModelsServiceProtocol,
        health: any HealthKitServiceProtocol,
        goals: any GoalServiceProtocol,
        modelContext: ModelContext,
        save: @escaping @MainActor (ModelContext) throws -> Void = { try $0.save() },
        userDefaults: UserDefaults = .standard
    ) {
        self.ai = ai
        self.health = health
        self.goals = goals
        self.modelContext = modelContext
        self.save = save
        self.userDefaults = userDefaults
    }

    /// Saves a four-week plan. The app works out the targets; the on-device model may write the words.
    ///
    /// - Returns: False when the plan was not saved.
    func createPlan(goal: TrainingGoal, level: FitnessLevel, daysPerWeek: Int) async -> Bool {
        guard !isCreating else { return false }
        isCreating = true
        defer { isCreating = false }

        let clampedDays = min(max(daysPerWeek, 1), 7)
        let recent = try? await RecentActivity.load(days: 14, from: health, goals: goals, userDefaults: userDefaults)
        let targets = goal.dailyTargets(level: level, recentAverage: recent?.average, dailyGoal: goals.currentGoal)
        let mode = ActivitySettings.current(userDefaults: userDefaults).activityMode
        let words = await ai.words(for: mode, Self.prompt(goal, level)) { (words: PlanWords) in words.usable }
            ?? PlanWords(summary: goal.description, tips: Self.tips)

        let plan = TrainingPlanRecord()
        plan.name = goal.displayName
        plan.planDescription = words.summary
        plan.primaryGoal = goal.rawValue
        plan.weeklyTargets = zip(targets, words.tips).enumerated().map { index, week in
            WeeklyTarget(
                weekNumber: index + 1,
                dailyStepTarget: week.0,
                activeDaysRequired: level == .beginner ? max(3, clampedDays - 1) : clampedDays,
                focusTip: week.1
            )
        }
        modelContext.insert(plan)
        do {
            try save(modelContext)
            Loggers.ai.info("training_plan.created", metadata: ["goal": goal.rawValue])
            return true
        } catch {
            modelContext.delete(plan)
            Loggers.ai.error("training_plan.create_failed", metadata: ["error": error.localizedDescription])
            return false
        }
    }

    func pausePlan(_ plan: TrainingPlanRecord) {
        guard plan.deletedAt == nil, plan.planStatus == .active else { return }
        change(plan) { $0.planStatus = .paused }
    }

    func resumePlan(_ plan: TrainingPlanRecord) {
        guard plan.deletedAt == nil, plan.planStatus == .paused else { return }
        change(plan) { $0.planStatus = .active }
    }

    func completePlan(_ plan: TrainingPlanRecord) {
        guard plan.deletedAt == nil, plan.planStatus == .active || plan.planStatus == .paused else { return }
        change(plan) {
            $0.planStatus = .completed
            $0.endDate = .now
        }
    }

    func deletePlan(_ plan: TrainingPlanRecord) {
        guard plan.deletedAt == nil else { return }
        change(plan) { $0.deletedAt = .now }
    }

    /// A change that cannot be saved is undone, so the screen never shows a state that a relaunch would lose.
    private func change(_ plan: TrainingPlanRecord, _ change: (TrainingPlanRecord) -> Void) {
        let before = (status: plan.status, endDate: plan.endDate, updatedAt: plan.updatedAt, deletedAt: plan.deletedAt)
        change(plan)
        plan.updatedAt = .now
        do {
            try save(modelContext)
        } catch {
            (plan.status, plan.endDate, plan.updatedAt, plan.deletedAt) = before
            Loggers.ai.error("training_plan.change_failed", metadata: ["error": error.localizedDescription])
        }
    }

    private static func prompt(_ goal: TrainingGoal, _ level: FitnessLevel) -> String {
        """
        Write the words for a four-week activity plan. \
        Goal: \(goal.rawValue.replacing("_", with: " ")). Level: \(level). \
        A summary of one or two sentences, and one practical tip for each week, in order. \
        The app already names the weeks and shows the numbers, so write neither.
        """
    }

    /// The app's own tips, for when the on-device model has none.
    private static var tips: [String] {
        [
            L10n.localized(
                "Start a little below your limit and make the routine easy to repeat.",
                comment: "Fallback focus tip for the first training week"
            ),
            L10n.localized(
                "Add volume gradually and protect your recovery between sessions.",
                comment: "Fallback focus tip for the second training week"
            ),
            L10n.localized(
                "Keep your strongest routine and prioritize consistency.",
                comment: "Fallback focus tip for the third training week"
            ),
            L10n.localized(
                "Finish the block with steady effort and confident form.",
                comment: "Fallback focus tip for the final training week"
            )
        ]
    }
}

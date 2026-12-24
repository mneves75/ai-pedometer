import Foundation
import SwiftData
import Testing

@testable import AIPedometer

/// Replays how advice has gone wrong: a model that is missing, slow, failing or writing what the app cannot show, and
/// people who switch between steps and pushes, ask again or leave while the answer is on its way.
@Suite("Property: Advice, workouts and plans")
@MainActor
struct AdvicePropertyTests {
    @Test("Every sentence is the app's own or a clean one written for that very question", arguments: UInt64(1)...60)
    func adviceFitsItsQuestion(seed: UInt64) async {
        var rng = SeededGenerator(seed: seed)
        let ai = MockFoundationModelsService()
        let advice = InsightService(ai: ai, now: { Self.now })
        var visits: [Task<Void, Never>] = []

        for _ in 0..<14 {
            ai.availability = rng.nextBool(probability: 0.8) ? .available : .unavailable(reason: .modelNotReady)
            ai.model = Self.model(rng.nextElement(from: ModelMood.allCases), turns: rng.nextInt(in: 0...6))
            let stage = rng.nextElement(from: DailyStage.allCases)
            let mode = rng.nextElement(from: ActivityTrackingMode.allCases)
            let previous = rng.nextBool(probability: 0.3) ? "Go for a walk." : nil
            let visit = Task {
                let text = await advice.suggestion(for: stage, mode: mode, insteadOf: previous)
                #expect(text == stage.suggestion || (mode == .steps && text == Self.idea(for: stage)))
            }
            visits.append(visit)
            for _ in 0..<rng.nextInt(in: 0...6) { await Task.yield() }
            if rng.nextBool(probability: 0.2) { visit.cancel() }
        }
        for visit in visits { await visit.value }

        // A failure is not kept, so the next visit asks again.
        let stage = rng.nextElement(from: DailyStage.allCases)
        ai.availability = .available
        ai.model = Self.model(.failing, turns: 1)
        #expect(await advice.suggestion(for: stage, mode: .steps, insteadOf: "Go for a walk.") == stage.suggestion)
        ai.model = Self.model(.helpful, turns: 3)
        var asked = ai.prompts.count

        // Visits that overlap share one answer, and it is kept until the user asks for another.
        async let first = advice.suggestion(for: stage, mode: .steps, insteadOf: nil)
        async let second = advice.suggestion(for: stage, mode: .steps, insteadOf: nil)
        #expect(await [first, second] == [Self.idea(for: stage), Self.idea(for: stage)])
        _ = await advice.suggestion(for: stage, mode: .steps, insteadOf: nil)
        asked += 1
        #expect(ai.prompts.count == asked)
        _ = await advice.suggestion(for: stage, mode: .steps, insteadOf: Self.idea(for: stage))
        asked += 1
        #expect(ai.prompts.count == asked)

        // The model has no useful ideas for wheelchair pushes, so it is not asked.
        #expect(await advice.suggestion(for: stage, mode: .wheelchairPushes, insteadOf: nil) == stage.suggestion)
        #expect(ai.prompts.count == asked)
    }

    /// Today used to count as a whole day, so every morning looked like a drop.
    @Test("Today changes nothing the app says about the days before it")
    func todayIsNotAFinishedDay() throws {
        for seed: UInt64 in 1...100 {
            var rng = SeededGenerator(seed: seed)
            let finished = Self.week(&rng)
            let today = DailyStepSummary(date: Self.now, steps: rng.nextInt(in: 0...40_000), distance: 0, floors: 0, calories: 0, goal: 8_000)
            let recent = RecentActivity(finished, mode: .steps, now: Self.now)
            #expect(RecentActivity((finished + [today]).shuffled(using: &rng), mode: .steps, now: Self.now) == recent)
            #expect((recent == nil) == finished.allSatisfy { $0.steps == 0 })
        }
        #expect(RecentActivity([], mode: .steps, now: Self.now) == nil)
    }

    @Test("Workout suggestions stay safe and round for any history, and ease off once the goal is met")
    func workoutSuggestionsAreSafe() {
        for seed: UInt64 in 1...200 {
            var rng = SeededGenerator(seed: seed)
            let goal = rng.nextInt(in: 1_000...60_000)
            let today = rng.nextElement(from: [0, rng.nextInt(in: 0...80_000), HealthCount.clamped(.greatestFiniteMagnitude)])
            let recent = RecentActivity(Self.week(&rng), mode: .steps, now: Self.now)
            let isWeekend = rng.nextBool()
            let suggestion = WorkoutSuggestion(today: today, goal: goal, recent: recent, isWeekend: isWeekend)

            #expect((1_000...30_000).contains(suggestion.target))
            #expect(suggestion.target <= goal + 125)
            #expect(suggestion.target.isMultiple(of: 250))
            let isDone = today >= goal || (recent?.goalDays ?? 0) >= 5
            #expect((suggestion.intent == .recover) == isDone)
            if !isDone {
                #expect(suggestion.target <= max(1_500, goal - today + 125))
                let isBehind = recent.map { $0.average < goal * 3 / 4 } ?? false
                #expect(suggestion.intent == (isBehind ? .build : isWeekend ? .explore : .maintain))
            }
        }
    }

    @Test("Plan targets never fall from week to week or leave the safe range, for any history")
    func planTargetsAreSafe() {
        for seed: UInt64 in 1...100 {
            var rng = SeededGenerator(seed: seed)
            let average = rng.nextElement(from: [nil, 0, rng.nextInt(in: 1...60_000), HealthCount.clamped(.greatestFiniteMagnitude)])
            for goal in TrainingGoal.allCases {
                for level in FitnessLevel.allCases {
                    let targets = goal.dailyTargets(level: level, recentAverage: average, dailyGoal: rng.nextInt(in: 1...100_000))
                    #expect(targets.count == 4)
                    #expect(targets == targets.sorted())
                    #expect(targets.allSatisfy { (1_500...50_000).contains($0) && $0.isMultiple(of: 250) })
                }
            }
        }
    }

    @Test("A plan is saved whole and once, or not at all", arguments: UInt64(1)...40)
    func plansAreSavedWholeOrNotAtAll(seed: UInt64) async throws {
        var rng = SeededGenerator(seed: seed)
        let saved = TestUserDefaults()
        defer { saved.reset() }
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.mainContext
        let mood = rng.nextElement(from: ModelMood.allCases)
        let ai = MockFoundationModelsService()
        let answer = Self.model(mood, turns: rng.nextInt(in: 1...4))
        let health = MockHealthKitService()
        health.dailySummariesToReturn = Self.week(&rng)
        if rng.nextBool(probability: 0.2) { health.errorToThrow = CocoaError(.fileReadUnknown) }
        var canSave = rng.nextBool(probability: 0.7)
        let plans = TrainingPlanService(
            ai: ai, health: health, goals: GoalService(persistence: persistence), modelContext: context,
            save: { context in
                guard canSave else { throw CocoaError(.fileWriteUnknown) }
                try context.save()
            },
            userDefaults: saved.defaults
        )
        let goal = rng.nextElement(from: TrainingGoal.allCases)
        let level = rng.nextElement(from: FitnessLevel.allCases)
        let daysPerWeek = rng.nextInt(in: 3...7)

        // The second tap comes while the model writes the first plan. Two `async let` calls need not overlap: on a
        // busy runner the first ended before the second began, and both plans were rightly saved.
        ai.model = { prompt in
            if ai.prompts.count == 1 {
                #expect(await plans.createPlan(goal: goal, level: level, daysPerWeek: daysPerWeek) == false)
            }
            return await answer(prompt)
        }
        #expect(await plans.createPlan(goal: goal, level: level, daysPerWeek: daysPerWeek) == canSave)
        #expect(ai.prompts.count == 1)
        try context.save()
        let records = try context.fetch(FetchDescriptor<TrainingPlanRecord>())
        #expect(records.count == (canSave ? 1 : 0))
        guard let plan = records.first else { return }

        let weeks = plan.weeklyTargets
        #expect(weeks.map(\.weekNumber) == [1, 2, 3, 4])
        #expect(weeks.allSatisfy { (3...daysPerWeek).contains($0.activeDaysRequired) })
        if mood == .helpful {
            #expect(plan.planDescription == Self.words.summary)
            #expect(weeks.map(\.focusTip) == Self.words.tips)
        } else {
            #expect(plan.planDescription == goal.description)
            #expect(weeks.allSatisfy { !$0.focusTip.isEmpty && $0.focusTip.modelText(upTo: 160) == $0.focusTip })
        }

        // A change that cannot be saved is undone, or a relaunch would lose what the screen shows.
        canSave = false
        let before = plan.stored
        for change in [plans.pausePlan, plans.resumePlan, plans.completePlan, plans.deletePlan] {
            change(plan)
            #expect(plan.stored == before)
        }
    }

    // MARK: - The model

    private enum ModelMood: CaseIterable {
        case helpful, padded, numeric, endless, silent, failing, confused
    }

    private static func model(_ mood: ModelMood, turns: Int) -> @MainActor (String) async -> MockFoundationModelsService.Answer {
        { prompt in
            for _ in 0..<turns { await Task.yield() }
            if prompt.contains("four-week") {
                return planWords(mood).map { .success($0) } ?? .failure(.guardrailViolation)
            }
            let stage = DailyStage.allCases.first { prompt.contains($0.prompt) }
            let idea = stage.map { Self.idea(for: $0) } ?? "The prompt has no stage"
            return switch mood {
            case .helpful: .success(ModelSentence(text: idea))
            case .padded: .success(ModelSentence(text: "\n  \(idea) "))
            case .numeric: .success(ModelSentence(text: "Walk 5 more minutes."))
            case .endless: .success(ModelSentence(text: String(repeating: idea, count: 9)))
            case .silent: .success(ModelSentence(text: "  "))
            case .failing: .failure(.guardrailViolation)
            case .confused: .success("Not a sentence")
            }
        }
    }

    private static func idea(for stage: DailyStage) -> String {
        "Idea: \(stage.prompt)"
    }

    private static let words = PlanWords(
        summary: "A steady plan that fits around your week.",
        tips: ["Start easy.", "Add a little.", "Keep the rhythm.", "Finish strong."]
    )

    private static func planWords(_ mood: ModelMood) -> PlanWords? {
        switch mood {
        case .helpful: words
        case .padded: PlanWords(summary: words.summary, tips: words.tips.dropLast())
        case .numeric: PlanWords(summary: words.summary, tips: ["Week 1"] + words.tips.dropFirst())
        case .endless: PlanWords(summary: String(repeating: words.summary, count: 9), tips: words.tips)
        case .silent: PlanWords(summary: " ", tips: words.tips)
        case .failing, .confused: nil
        }
    }

    // MARK: - The days

    private static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// Up to seven finished days before `now`, sometimes with extreme or no activity.
    private static func week(_ rng: inout SeededGenerator) -> [DailyStepSummary] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let busiest = rng.nextElement(from: [0, 3_000, 20_000, HealthCount.clamped(.greatestFiniteMagnitude)])
        return (1...rng.nextInt(in: 1...7)).compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: today).map { day in
                DailyStepSummary(date: day, steps: rng.nextInt(in: 0...busiest), distance: 0, floors: 0, calories: 0, goal: 8_000)
            }
        }
    }
}

private extension TrainingPlanRecord {
    var stored: [String] {
        [status, "\(updatedAt.timeIntervalSince1970)", endDate?.description ?? "", deletedAt?.description ?? ""]
    }
}

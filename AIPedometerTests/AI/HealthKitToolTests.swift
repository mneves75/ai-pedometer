import Foundation
import Testing

@testable import AIPedometer

@MainActor
struct HealthKitToolTests {
    @Test("HealthKit data tool uses activity units and settings")
    func healthKitDataToolUsesActivityUnits() async throws {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }
        testDefaults.defaults.set(
            ActivityTrackingMode.wheelchairPushes.rawValue,
            forKey: AppConstants.UserDefaultsKeys.activityTrackingMode
        )

        let persistence = PersistenceController(inMemory: true)
        let goalService = GoalService(persistence: persistence)
        goalService.setGoal(7_500)

        let healthKit = MockHealthKitService()
        healthKit.dailySummariesToReturn = [
            DailyStepSummary(
                date: Date(timeIntervalSince1970: 1_700_000_000),
                steps: 2000,
                distance: 1600,
                floors: 0,
                calories: 180,
                goal: 7_500
            )
        ]

        let tool = HealthKitDataTool(
            healthKitService: healthKit,
            goalService: goalService,
            userDefaultsSuiteName: testDefaults.suiteName
        )

        let response = try await tool.call(arguments: .init(days: 7))

        let unitName = ActivityTrackingMode.wheelchairPushes.unitName
        let goalPrefix = AppLanguage.defaultLanguageCode == "pt-BR" ? "Meta:" : "Goal:"

        #expect(healthKit.lastFetchDailySummariesArgs?.activityMode == .wheelchairPushes)
        #expect(healthKit.lastFetchDailySummariesArgs?.days == 7)
        #expect(response.contains("\(unitName.capitalized):"))
        #expect(extractNumber(after: goalPrefix, in: response) == 7_500)
        #expect(line(after: goalPrefix, in: response)?.contains(unitName) ?? false)
    }

    @Test("HealthKit data tool uses the goal effective on each summary date")
    func healthKitDataToolUsesHistoricalGoals() async throws {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }

        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.mainContext
        let summaryDate = Date(timeIntervalSince1970: 1_700_000_000)
        context.insert(
            StepGoal(
                dailySteps: 6_000,
                startDate: summaryDate.addingTimeInterval(-86_400),
                endDate: summaryDate.addingTimeInterval(86_400)
            )
        )
        context.insert(
            StepGoal(
                dailySteps: 12_000,
                startDate: summaryDate.addingTimeInterval(172_800)
            )
        )
        try context.save()

        let goalService = GoalService(persistence: persistence)
        let healthKit = MockHealthKitService()
        healthKit.dailySummariesToReturn = [
            DailyStepSummary(
                date: summaryDate,
                steps: 7_000,
                distance: 5_600,
                floors: 2,
                calories: 350,
                goal: 12_000
            )
        ]
        let tool = HealthKitDataTool(
            healthKitService: healthKit,
            goalService: goalService,
            userDefaultsSuiteName: testDefaults.suiteName
        )

        let response = try await tool.call(arguments: .init(days: 7))
        let goalPrefix = AppLanguage.defaultLanguageCode == "pt-BR" ? "Meta:" : "Goal:"
        let statusPrefix = "Status:"
        let goalMet = L10n.localized("Goal Met", comment: "AI tool goal status when met")

        #expect(goalService.currentGoal == 12_000)
        #expect(extractNumber(after: goalPrefix, in: response) == 6_000)
        #expect(line(after: statusPrefix, in: response)?.contains(goalMet) ?? false)
    }

    @Test("HealthKit data tool clamps model-supplied days to 1...90", arguments: zip([0, 90, 10_000], [1, 90, 90]))
    func healthKitDataToolClampsDays(requested: Int, fetched: Int) async throws {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }

        let goalService = GoalService(persistence: PersistenceController(inMemory: true))
        let healthKit = MockHealthKitService()
        let tool = HealthKitDataTool(
            healthKitService: healthKit,
            goalService: goalService,
            userDefaultsSuiteName: testDefaults.suiteName
        )

        _ = try await tool.call(arguments: .init(days: requested))

        #expect(healthKit.lastFetchDailySummariesArgs?.days == fetched)
    }

    @Test("HealthKit data tool opens with totals the model would otherwise miscalculate")
    func healthKitDataToolLeadsWithComputedTotals() async throws {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }
        let goalService = GoalService(persistence: PersistenceController(inMemory: true))
        goalService.setGoal(6_000)
        let healthKit = MockHealthKitService()
        healthKit.dailySummariesToReturn = [
            DailyStepSummary(date: Date(timeIntervalSince1970: 1_700_000_000), steps: 4_000, distance: 3_000, floors: 0, calories: 100, goal: 6_000),
            DailyStepSummary(date: Date(timeIntervalSince1970: 1_700_086_400), steps: 6_001, distance: 4_500, floors: 0, calories: 150, goal: 6_000)
        ]
        let tool = HealthKitDataTool(
            healthKitService: healthKit,
            goalService: goalService,
            userDefaultsSuiteName: testDefaults.suiteName
        )

        let response = try await tool.call(arguments: .init(days: 2))
        let firstLine = String(response.split(separator: "\n").first ?? "")

        #expect(firstLine.contains(Formatters.stepCountString(10_001)))
        #expect(firstLine.contains(Formatters.stepCountString(5_000)))
        #expect(firstLine.contains("1"))
        #expect(firstLine.contains("2"))
    }

    @Test("HealthKit data tool reads the last 7 days when the model omits the period")
    func healthKitDataToolDefaultsToAWeek() async throws {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }
        let healthKit = MockHealthKitService()
        let tool = HealthKitDataTool(
            healthKitService: healthKit,
            goalService: GoalService(persistence: PersistenceController(inMemory: true)),
            userDefaultsSuiteName: testDefaults.suiteName
        )

        _ = try await tool.call(arguments: .init(days: nil))

        #expect(healthKit.lastFetchDailySummariesArgs?.days == 7)
    }

    @Test("HealthKit data tool skips when sync disabled")
    func healthKitDataToolSkipsWhenSyncDisabled() async throws {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }
        testDefaults.defaults.set(false, forKey: AppConstants.UserDefaultsKeys.healthKitSyncEnabled)

        let persistence = PersistenceController(inMemory: true)
        let goalService = GoalService(persistence: persistence)
        goalService.setGoal(7_500)

        let healthKit = MockHealthKitService()
        healthKit.dailySummariesToReturn = [
            DailyStepSummary(
                date: Date(timeIntervalSince1970: 1_700_000_000),
                steps: 2000,
                distance: 1600,
                floors: 0,
                calories: 180,
                goal: 7_500
            )
        ]

        let tool = HealthKitDataTool(
            healthKitService: healthKit,
            goalService: goalService,
            userDefaultsSuiteName: testDefaults.suiteName
        )

        let response = try await tool.call(arguments: .init(days: 7))
        let title = String(
            localized: "HealthKit Sync is Off",
            comment: "AI tool response title when HealthKit sync is disabled"
        )

        #expect(healthKit.lastFetchDailySummariesArgs == nil)
        #expect(response.contains(title))
    }

    @Test("Goal data tool returns goal with activity unit")
    func goalDataToolUsesActivityUnits() async throws {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }
        testDefaults.defaults.set(
            ActivityTrackingMode.wheelchairPushes.rawValue,
            forKey: AppConstants.UserDefaultsKeys.activityTrackingMode
        )

        let persistence = PersistenceController(inMemory: true)
        let goalService = GoalService(persistence: persistence)
        goalService.setGoal(3_000)

        let tool = GoalDataTool(goalService: goalService, userDefaultsSuiteName: testDefaults.suiteName)
        let response = try await tool.call(arguments: .init())

        let unitName = ActivityTrackingMode.wheelchairPushes.unitName
        let goalPrefix = localizedPrefix(for: "Current daily goal: %@ %@")

        #expect(extractNumber(after: goalPrefix, in: response) == 3_000)
        #expect(response.contains(unitName))
    }
}

private func line(after prefix: String, in response: String) -> String? {
    response.split(separator: "\n").first { $0.hasPrefix(prefix) }.map(String.init)
}

private func extractNumber(after prefix: String, in response: String) -> Int? {
    guard let line = line(after: prefix, in: response) else { return nil }
    let digits = line.filter(\.isNumber)
    return Int(digits)
}

private func localizedPrefix(for key: String.LocalizationValue) -> String {
    let format = String(localized: key, comment: "Localization key for tests")
    if let range = format.range(of: "%") {
        return format[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
    }
    return format.trimmingCharacters(in: .whitespaces)
}

import Foundation
import SwiftData
import Testing

@testable import AIPedometer

@MainActor
struct TrainingPlanRecordTests {
    @Test("currentWeek uses 7-day windows from the start date")
    func currentWeekUsesSevenDayWindows() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let startDate = Date(timeIntervalSince1970: 1_700_000_000)
        let record = makeRecord(startDate: startDate, weeks: 4)

        let threeDaysLater = calendar.date(byAdding: .day, value: 3, to: startDate) ?? startDate
        #expect(record.currentWeek(on: threeDaysLater, calendar: calendar) == 1)

        let eightDaysLater = calendar.date(byAdding: .day, value: 8, to: startDate) ?? startDate
        #expect(record.currentWeek(on: eightDaysLater, calendar: calendar) == 2)
    }

    @Test("currentWeek clamps to available targets")
    func currentWeekClampsToAvailableTargets() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let startDate = Date(timeIntervalSince1970: 1_700_000_000)
        let record = makeRecord(startDate: startDate, weeks: 4)

        let thirtyDaysLater = calendar.date(byAdding: .day, value: 30, to: startDate) ?? startDate
        #expect(record.currentWeek(on: thirtyDaysLater, calendar: calendar) == 4)
    }

    @Test("currentWeek returns 0 when no weekly targets exist")
    func currentWeekReturnsZeroWithoutTargets() {
        let record = makeRecord(startDate: Date(timeIntervalSince1970: 1_700_000_000), weeks: 0)
        #expect(record.currentWeek == 0)
    }

    @Test("invalid status does not remain active")
    func invalidStatusDoesNotRemainActive() {
        let record = makeRecord(startDate: Date(timeIntervalSince1970: 1_700_000_000), weeks: 2)
        record.status = "broken"

        #expect(record.planStatus == .abandoned)
        #expect(!record.isActive)
    }

    @Test("invalid weekly target payload is treated as inactive")
    func invalidWeeklyTargetsPayloadIsInactive() {
        let record = makeRecord(startDate: Date(timeIntervalSince1970: 1_700_000_000), weeks: 2)
        record.weeklyTargetsJSON = Data("invalid".utf8)

        #expect(record.weeklyTargets.isEmpty)
        #expect(!record.hasValidPlanData)
        #expect(!record.isActive)
    }

    private func makeRecord(startDate: Date, weeks: Int) -> TrainingPlanRecord {
        let record = TrainingPlanRecord()
        record.startDate = startDate
        if weeks > 0 {
            record.weeklyTargets = (1...weeks).map { index in
                WeeklyTarget(
                    weekNumber: index,
                    dailyStepTarget: 6000,
                    activeDaysRequired: 5,
                    focusTip: "Focus on consistency"
                )
            }
        } else {
            record.weeklyTargets = []
        }
        return record
    }

    @Test("TrainingPlanService rejects invalid transitions from terminal or deleted plans and clamps daysPerWeek")
    func serviceGuardsTerminalTransitionsAndClampsDays() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.mainContext
        let ai = MockFoundationModelsService()
        ai.availability = .unavailable(reason: .modelNotReady)
        let service = TrainingPlanService(
            ai: ai,
            health: MockHealthKitService(),
            goals: GoalService(persistence: persistence),
            modelContext: context
        )

        let created = await service.createPlan(goal: .reach10k, level: .intermediate, daysPerWeek: 99)
        #expect(created)
        let plan = try #require(context.fetch(FetchDescriptor<TrainingPlanRecord>()).first)
        #expect(plan.weeklyTargets.allSatisfy { (1...7).contains($0.activeDaysRequired) })

        service.completePlan(plan)
        #expect(plan.planStatus == .completed)
        let completedEnd = plan.endDate
        service.resumePlan(plan)
        #expect(plan.planStatus == .completed)
        service.pausePlan(plan)
        #expect(plan.planStatus == .completed)
        service.completePlan(plan)
        #expect(plan.endDate == completedEnd)

        service.deletePlan(plan)
        let deletedAt = plan.deletedAt
        #expect(deletedAt != nil)
        service.deletePlan(plan)
        #expect(plan.deletedAt == deletedAt)
        service.resumePlan(plan)
        #expect(plan.planStatus == .completed)

        let abandonedCreated = await service.createPlan(goal: .reach10k, level: .intermediate, daysPerWeek: 4)
        #expect(abandonedCreated)
        let plans = try context.fetch(FetchDescriptor<TrainingPlanRecord>())
        let abandoned = try #require(plans.first { $0.id != plan.id })
        abandoned.status = TrainingPlanRecord.PlanStatus.abandoned.rawValue
        let abandonedEnd = abandoned.endDate
        service.resumePlan(abandoned)
        service.pausePlan(abandoned)
        service.completePlan(abandoned)
        #expect(abandoned.planStatus == .abandoned)
        #expect(abandoned.endDate == abandonedEnd)
    }

    @Test("Randomized TrainingPlanService transitions enforce terminal immutability and clamped daysPerWeek")
    func randomizedTransitionsEnforceInvariants() async throws {
        for seed: UInt64 in 1...40 {
            var rng = SeededGenerator(seed: seed)
            let persistence = PersistenceController(inMemory: true)
            let context = persistence.container.mainContext
            let ai = MockFoundationModelsService()
            ai.availability = .unavailable(reason: .modelNotReady)
            let service = TrainingPlanService(
                ai: ai,
                health: MockHealthKitService(),
                goals: GoalService(persistence: persistence),
                modelContext: context
            )
            let levels: [FitnessLevel] = [.beginner, .intermediate, .advanced]
            let level = rng.nextElement(from: levels)
            let requestedDays = rng.nextInt(in: -5...20)
            let created = await service.createPlan(goal: .reach10k, level: level, daysPerWeek: requestedDays)
            #expect(created)
            let plan = try #require(context.fetch(FetchDescriptor<TrainingPlanRecord>()).first)
            let clamped = min(max(requestedDays, 1), 7)
            let expectedDays = level == .beginner ? max(3, clamped - 1) : clamped
            #expect(plan.weeklyTargets.allSatisfy { (1...7).contains($0.activeDaysRequired) })
            #expect(plan.weeklyTargets.allSatisfy { $0.activeDaysRequired == expectedDays })

            var lockedStatus: TrainingPlanRecord.PlanStatus?
            var lockedEndDate: Date?
            var lockedDeletedAt: Date?

            for _ in 0..<12 {
                switch rng.nextInt(in: 0...4) {
                case 0: service.pausePlan(plan)
                case 1: service.resumePlan(plan)
                case 2: service.completePlan(plan)
                case 3: service.deletePlan(plan)
                default:
                    if plan.deletedAt == nil && plan.planStatus != .completed && plan.planStatus != .abandoned {
                        plan.status = TrainingPlanRecord.PlanStatus.abandoned.rawValue
                    }
                }

                if let lockedDeletedAt {
                    #expect(plan.deletedAt == lockedDeletedAt)
                    #expect(plan.planStatus == lockedStatus)
                } else if plan.deletedAt != nil {
                    lockedDeletedAt = plan.deletedAt
                    lockedStatus = plan.planStatus
                }

                if let lockedStatus, lockedStatus == .completed || lockedStatus == .abandoned {
                    #expect(plan.planStatus == lockedStatus)
                    #expect(plan.endDate == lockedEndDate)
                } else if plan.planStatus == .completed || plan.planStatus == .abandoned {
                    lockedStatus = plan.planStatus
                    lockedEndDate = plan.endDate
                }
            }
        }
    }
}

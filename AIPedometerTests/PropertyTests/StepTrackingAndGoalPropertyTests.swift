import Foundation
import SwiftData
import Testing

@testable import AIPedometer

@Suite("Property: Step Tracking and Goals")
@MainActor
struct StepTrackingAndGoalPropertyTests {
    @Test("DailyStepCalculator produces non-empty monotonic daily ranges and exact midnight detection")
    func calculatorRangeAndMidnightInvariants() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let calculator = DailyStepCalculator(calendar: calendar)

        for seed: UInt64 in 1...100 {
            var rng = SeededGenerator(seed: seed)
            let timestamp = Double(rng.nextInt(in: 1_700_000_000...1_850_000_000))
            let reference = Date(timeIntervalSince1970: timestamp)
            let start = calculator.startOfDay(for: reference)
            let end = calculator.endOfDay(for: reference)

            #expect(start <= reference)
            #expect(reference < end)
            #expect(calculator.didCrossMidnight(previousDate: start, currentDate: end))
            #expect(!calculator.didCrossMidnight(previousDate: start, currentDate: reference))

            let days = rng.nextInt(in: 1...30)
            let ranges = calculator.dailyRanges(days: days, endingOn: reference)
            #expect(ranges.count == days)
            for index in ranges.indices {
                #expect(ranges[index].start < ranges[index].end)
                if index > 0 {
                    #expect(ranges[index].start > ranges[index - 1].start)
                }
            }
        }
    }

    @Test("Only valid goal edits persist, with contiguous intervals and one open goal")
    func goalServiceValidationAndCacheConsistency() throws {
        for seed: UInt64 in 1...40 {
            var rng = SeededGenerator(seed: seed)
            let persistence = PersistenceController(inMemory: true)
            let goalService = GoalService(persistence: persistence)
            var accepted: [Int] = []

            for _ in 0..<15 {
                let candidate = rng.nextInt(in: -5_000...25_000)
                let saved = goalService.setGoal(candidate)
                #expect(saved == (candidate > 0))
                if candidate > 0 { accepted.append(candidate) }
                #expect(goalService.currentGoal == (accepted.last ?? AppConstants.defaultDailyGoal))
            }
            let descriptor = FetchDescriptor<StepGoal>(sortBy: [SortDescriptor(\.startDate)])
            let history = try persistence.container.mainContext.fetch(descriptor)
            #expect(history.map(\.dailySteps) == accepted)
            #expect(history.last?.endDate == nil)
            for (previous, next) in zip(history, history.dropFirst()) {
                #expect(previous.endDate == next.startDate)
            }
        }
    }

    @Test("Alternating regions preserves unit preference, space and kilometer threshold")
    func regionalUnitsFollowEachRequest() {
        let imperial = Locale(identifier: "en_GB")
        let metric = Locale(identifier: "en_US@measure=metric")
        for meters in [0.0, 1.0, 999.49, 999.5, 999.51, 1_000, 5_980, 42_195] {
            for (locale, unit) in [(imperial, "mi"), (metric, meters < 999.5 ? "m" : "km")] {
                let distance = Formatters.distanceString(meters: meters, locale: locale)
                #expect(distance.split(whereSeparator: \.isWhitespace).last == Substring(unit))
            }
        }
    }

    @Test("shouldReloadWidgets obeys day-change, mode-change, first-load, and delta thresholds")
    func widgetReloadThrottleInvariants() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let day1 = calendar.date(from: DateComponents(year: 2026, month: 8, day: 10, hour: 12))!

        for seed: UInt64 in 1...120 {
            var rng = SeededGenerator(seed: seed)
            let oldSteps = rng.nextInt(in: 0...25_000)
            let newSteps = rng.nextInt(in: 0...25_000)
            let elapsedSeconds = TimeInterval(rng.nextInt(in: 0...600))
            let dayOffset = rng.nextBool(probability: 0.25) ? 1 : 0
            let now = calendar.date(byAdding: .day, value: dayOffset, to: day1)!
                .addingTimeInterval(elapsedSeconds)
            let oldMode = rng.nextElement(from: ActivityTrackingMode.allCases)
            let newMode = rng.nextElement(from: ActivityTrackingMode.allCases)

            let shouldReload = StepTrackingService.shouldReloadWidgets(
                lastReloadAt: day1,
                lastReloadSteps: oldSteps,
                newSteps: newSteps,
                lastReloadMode: oldMode,
                newMode: newMode,
                now: now,
                calendar: calendar,
                minInterval: 300,
                minDeltaSteps: 200
            )

            if oldMode != newMode || dayOffset != 0 {
                #expect(shouldReload)
            } else if elapsedSeconds < 300 && abs(newSteps - oldSteps) < 200 {
                #expect(!shouldReload)
            } else {
                #expect(shouldReload)
            }
        }
    }
}

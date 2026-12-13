import Foundation
import Testing

@testable import AIPedometer

@Suite("Property: SharedStepData")
struct SharedStepDataPropertyTests {
    @Test("Hostile and extreme SharedStepData JSON payloads always decode bounded non-negative values")
    func decoderClampsNegativeAndOverflowingInputs() throws {
        let extremeInts = [Int.min, -100, -1, 0, 5_000, Int.max / 2, Int.max]
        let extremeDoubles: [Any] = [-100.0, -0.1, 0.0, 0.5, 2.5]

        for seed: UInt64 in 1...100 {
            var rng = SeededGenerator(seed: seed)
            let weeklyCount = rng.nextInt(in: 0...14)
            let weekly = (0..<weeklyCount).map { _ in rng.nextElement(from: extremeInts) }
            let jsonObject: [String: Any] = [
                "todaySteps": rng.nextElement(from: extremeInts),
                "goalSteps": rng.nextElement(from: extremeInts),
                "goalProgress": rng.nextElement(from: extremeDoubles),
                "currentStreak": rng.nextElement(from: extremeInts),
                "lastUpdated": Double(rng.nextInt(in: 1_700_000_000...1_800_000_000)),
                "weeklySteps": weekly,
                "activityMode": rng.nextBool() ? "steps" : "unknownV99"
            ]

            let data = try JSONSerialization.data(withJSONObject: jsonObject)
            let decoded = try JSONDecoder().decode(SharedStepData.self, from: data)
            #expect(decoded.todaySteps >= 0)
            #expect(decoded.todaySteps <= Int.max / 1_000)
            #expect(decoded.goalSteps >= 0)
            #expect(decoded.currentStreak >= 0)
            #expect(decoded.goalProgress.isFinite && decoded.goalProgress >= 0)
            #expect(decoded.weeklySteps.count <= 7)
            #expect(decoded.weeklySteps.allSatisfy { $0 >= 0 && $0 <= Int.max / 1_000 })
        }
    }

    @Test("Widgets and Watch keep counts on their civil day across 23- and 25-hour days",
          arguments: [(3, 8, 23), (11, 1, 25)])
    func normalizedForRenderingDayRolloverInvariants(month: Int, day: Int, hours: Int) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let baseDate = try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day)))
        let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: baseDate))
        #expect(tomorrow.timeIntervalSince(baseDate) == Double(hours * 3_600))

        for seed: UInt64 in 1...120 {
            var rng = SeededGenerator(seed: seed)
            let steps = rng.nextInt(in: 0...25_000)
            let goal = rng.nextInt(in: 1...20_000)
            let streak = rng.nextInt(in: 0...100)
            let weekly = (0..<rng.nextInt(in: 0...7)).map { _ in rng.nextInt(in: 1...20_000) }
            let dayOffset = Int(seed % 13) - 2
            let renderDate = try #require(calendar.date(byAdding: .day, value: dayOffset, to: baseDate))

            let data = SharedStepData(
                todaySteps: steps,
                goalSteps: goal,
                goalProgress: Double(steps) / Double(goal),
                currentStreak: streak,
                lastUpdated: baseDate,
                weeklySteps: weekly,
                activityMode: rng.nextElement(from: ActivityTrackingMode.allCases)
            )

            let normalized = try #require(SharedStepData.widgetSnapshotData(
                stored: data, isPreview: false, at: renderDate, calendar: calendar
            ))
            let watch = WatchPayload(
                todaySteps: steps, goalSteps: goal, goalProgress: data.goalProgress,
                currentStreak: streak, lastUpdated: baseDate, weeklySteps: weekly, activityMode: data.activityMode
            ).normalizedForRendering(at: renderDate, calendar: calendar)
            let expectedWeek = weekly.indices.map { index in
                dayOffset >= 0 && weekly.indices.contains(index + dayOffset) ? weekly[index + dayOffset] : 0
            }
            #expect(normalized.goalSteps == goal)
            #expect(normalized.activityMode == data.activityMode)
            #expect(normalized.weeklySteps == expectedWeek)
            #expect(watch.weeklySteps == expectedWeek)
            #expect(watch.todaySteps == normalized.todaySteps)
            #expect(watch.currentStreak == normalized.currentStreak)
            #expect(watch.goalProgress == normalized.goalProgress)

            if dayOffset == 0 {
                #expect(normalized.todaySteps == steps)
                #expect(normalized.currentStreak == streak)
            } else {
                #expect(normalized.todaySteps == 0)
                #expect(normalized.goalProgress == 0)
                if dayOffset == 1 && steps >= goal {
                    #expect(normalized.currentStreak == streak)
                } else {
                    #expect(normalized.currentStreak == 0)
                }
            }
        }
    }
}

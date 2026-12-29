import Foundation
import SwiftData
import Testing

@testable import AIPedometer

@Suite("Formal State Machine Race Reproducers", .serialized)
@MainActor
struct StateMachineRaceReproducerTests {
    @Test("Concurrent startWorkout calls during orphan cleanup create at most one session")
    func concurrentStartWorkoutCreatesAtMostOneSession() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.mainContext
        let liveActivity = OrderedLiveActivityManager()
        let controller = WorkoutSessionController(
            modelContext: context,
            healthKitService: WorkoutSessionHealthKitStub(),
            metricsSource: MockMetricsSource(),
            liveActivityManager: liveActivity
        )

        let firstStart = Task { await controller.startWorkout(type: .outdoorWalk, targetSteps: nil) }
        await liveActivity.waitUntilOrphanCleanupBegins()
        let secondStart = Task { await controller.startWorkout(type: .hike, targetSteps: nil) }
        await Task.yield()

        liveActivity.finishOrphanCleanup()
        await firstStart.value
        await secondStart.value

        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        #expect(sessions.count == 1)
        #expect(liveActivity.events.filter { $0 == .started }.count == 1)
        await controller.discardWorkout()
    }

    @Test("Pause during in-flight Live Activity update does not restore stale throttle watermark")
    func pauseClearsThrottleEvenWhileUpdateInFlight() async {
        let persistence = PersistenceController(inMemory: true)
        let metricsSource = MockMetricsSource()
        metricsSource.snapshotToReturn = PedometerSnapshot(steps: 100, distance: 80, floorsAscended: 0)
        let liveActivity = SuspendingUpdateLiveActivityManager()
        var currentDate = Date(timeIntervalSince1970: 1_000)
        let controller = WorkoutSessionController(
            modelContext: persistence.container.mainContext,
            healthKitService: WorkoutSessionHealthKitStub(),
            metricsSource: metricsSource,
            liveActivityManager: liveActivity,
            now: { currentDate }
        )

        await controller.startWorkout(type: .outdoorWalk, targetSteps: nil)
        liveActivity.suspendNextUpdate = true
        metricsSource.snapshotToReturn = PedometerSnapshot(steps: 140, distance: 112, floorsAscended: 0)
        let inFlightRefresh = Task { await controller.refreshMetrics() }
        await liveActivity.waitUntilUpdateEntered()

        // User pauses while update(140) is still awaiting, and even resumes before the stale update returns.
        controller.pauseWorkout()
        currentDate = currentDate.addingTimeInterval(1)
        controller.resumeWorkout()
        liveActivity.resumeSuspendedUpdate()
        await inFlightRefresh.value

        // After resume, a 1s / 1-step refresh must publish immediately because resume reset throttle.
        // Without throttle generation guard, the stale in-flight update(140) resumes after resumeWorkout()
        // and writes lastLiveActivityUpdateAt=1000, lastLiveActivityUpdateSteps=140, suppressing this update
        // (|141 - 140| < 25, 1s < 20s).
        metricsSource.snapshotToReturn = PedometerSnapshot(steps: 1, distance: 1, floorsAscended: 0)
        // Note: `pauseWorkout()` sets `accumulatedSteps = 140`, so snapshot(steps: 1) totals 141.
        let countBeforePostResumeRefresh = liveActivity.updates.count
        await controller.refreshMetrics()

        #expect(liveActivity.updates.count > countBeforePostResumeRefresh)
        await controller.discardWorkout()
    }

    @Test("Midnight rollover during StepTrackingService HealthKit await prevents yesterday's steps overwriting today")
    func midnightRolloverDuringRefreshDoesNotOverwriteNewDay() async throws {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }
        let calendar = Calendar(identifier: .gregorian)
        var now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 23, minute: 59, second: 58))!
        let healthKit = MockHealthKitService()
        let motion = MockMotionService()
        let fetchEntered = ReproLatch()
        let releaseFetch = ReproLatch()

        let service = StepTrackingService(
            healthKitService: healthKit,
            motionService: motion,
            healthAuthorization: HealthKitAuthorization(),
            goalService: GoalService(persistence: PersistenceController(inMemory: true)),
            badgeService: BadgeService(persistence: PersistenceController(inMemory: true)),
            dataStore: SharedDataStore(userDefaults: testDefaults.defaults),
            streakCalculator: MockStreakCalculator(result: StreakResult(count: 0, todayIncluded: false, streakStartDate: nil)),
            userDefaults: testDefaults.defaults,
            calculator: DailyStepCalculator(calendar: calendar),
            now: { now },
            sendToWatch: { _ in }
        )
        await service.start()
        let day1LiveHandler = try #require(motion.liveUpdateHandlers.first)

        healthKit.fetchStepsHandler = { _, _ in
            fetchEntered.signal()
            await releaseFetch.wait()
            return 8_765
        }

        let refreshTask = Task { await service.refreshTodayData() }
        await fetchEntered.wait()

        // Cross midnight while Day 1's fetchSteps(8_765) is still suspended.
        now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 0, minute: 0, second: 2))!
        releaseFetch.signal()
        await refreshTask.value

        #expect(service.todaySteps == 0)

        // A late callback arriving on Day 1's invalidated pedometer stream must NOT resurrect yesterday's steps.
        day1LiveHandler(PedometerSnapshot(steps: 9_999, distance: 7_500, floorsAscended: 2))
        #expect(service.todaySteps == 0)

        // A callback on Day 2's fresh stream still updates normally.
        let day2LiveHandler = try #require(motion.liveUpdateHandlers.last)
        day2LiveHandler(PedometerSnapshot(steps: 42, distance: 32, floorsAscended: 0))
        #expect(service.todaySteps == 42)
    }

    @Test("Switching to wheelchair mode while a steps refresh is suspended aborts the steps commit")
    func modeSwitchToWheelchairDuringRefreshAbortsStepsCommit() async throws {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }
        let healthKit = MockHealthKitService()
        let motion = MockMotionService()
        let fetchEntered = ReproLatch()
        let releaseFetch = ReproLatch()
        var publishedSnapshots: [SharedStepData] = []

        healthKit.fetchStepsHandler = { _, _ in
            fetchEntered.signal()
            await releaseFetch.wait()
            return 5_000
        }

        let service = StepTrackingService(
            healthKitService: healthKit,
            motionService: motion,
            healthAuthorization: HealthKitAuthorization(),
            goalService: GoalService(persistence: PersistenceController(inMemory: true)),
            badgeService: BadgeService(persistence: PersistenceController(inMemory: true)),
            dataStore: SharedDataStore(userDefaults: testDefaults.defaults),
            streakCalculator: MockStreakCalculator(result: StreakResult(count: 0, todayIncluded: false, streakStartDate: nil)),
            userDefaults: testDefaults.defaults,
            now: { Date(timeIntervalSince1970: 1_800_000_000) },
            sendToWatch: { publishedSnapshots.append($0) }
        )

        let staleStepsRefresh = Task { await service.refreshTodayData() }
        await fetchEntered.wait()

        testDefaults.defaults.set(
            ActivityTrackingMode.wheelchairPushes.rawValue,
            forKey: AppConstants.UserDefaultsKeys.activityTrackingMode
        )
        let settingsRefresh = Task { await service.applySettingsChange() }
        try await waitForRaceCondition { motion.stopLiveUpdatesCallCount == 1 }

        releaseFetch.signal()
        await staleStepsRefresh.value
        await settingsRefresh.value

        #expect(service.todaySteps == 0)
        #expect(!publishedSnapshots.contains { $0.todaySteps == 5_000 })
        #expect(!publishedSnapshots.contains { $0.activityMode == .wheelchairPushes && $0.todaySteps > 0 })
        #expect(testDefaults.defaults.sharedStepData?.activityMode == .wheelchairPushes)
        #expect(testDefaults.defaults.sharedStepData?.todaySteps == 0)
    }

    @Test("Post-midnight Motion refresh restarts yesterday's live pedometer stream")
    func postMidnightMotionRefreshRestartsStaleLiveStream() async throws {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }
        testDefaults.defaults.set(false, forKey: AppConstants.UserDefaultsKeys.healthKitSyncEnabled)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let day1Now = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 23, minute: 59, second: 58))
        )
        let day2Now = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 0, minute: 5, second: 0))
        )
        let day1Start = calendar.startOfDay(for: day1Now)
        let day2Start = calendar.startOfDay(for: day2Now)
        var currentNow = day1Now
        let healthKit = MockHealthKitService()
        let motion = MockMotionService()
        motion.snapshotToReturn = PedometerSnapshot(steps: 1_200, distance: 900, floorsAscended: 2)

        let service = StepTrackingService(
            healthKitService: healthKit,
            motionService: motion,
            healthAuthorization: HealthKitAuthorization(),
            goalService: GoalService(persistence: PersistenceController(inMemory: true)),
            badgeService: BadgeService(persistence: PersistenceController(inMemory: true)),
            dataStore: SharedDataStore(userDefaults: testDefaults.defaults),
            streakCalculator: MockStreakCalculator(result: StreakResult(count: 0, todayIncluded: false, streakStartDate: nil)),
            userDefaults: testDefaults.defaults,
            calculator: DailyStepCalculator(calendar: calendar),
            now: { currentNow },
            sendToWatch: { _ in }
        )

        await service.start()
        let day1LiveHandler = try #require(motion.liveUpdateHandlers.first)
        #expect(service.todaySteps == 1_200)
        #expect(motion.liveUpdateStartDates == [day1Start])

        // Advance past midnight and run a Motion refresh before any live pedometer callback arrives.
        currentNow = day2Now
        motion.snapshotToReturn = PedometerSnapshot(steps: 15, distance: 11, floorsAscended: 0)
        await service.refreshTodayData()

        #expect(service.todaySteps == 15)
        #expect(motion.liveUpdateStartDates == [day1Start, day2Start])

        day1LiveHandler(PedometerSnapshot(steps: 9_999, distance: 7_500, floorsAscended: 10))
        #expect(service.todaySteps == 15)

        let day2LiveHandler = try #require(motion.liveUpdateHandlers.last)
        day2LiveHandler(PedometerSnapshot(steps: 25, distance: 18, floorsAscended: 0))
        #expect(service.todaySteps == 25)
    }

    @Test("Post-midnight HealthKit refresh restarts yesterday's live pedometer stream")
    func postMidnightHealthKitRefreshRestartsStaleLiveStream() async throws {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let day1Now = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 23, minute: 59, second: 58))
        )
        let day2Now = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 0, minute: 5, second: 0))
        )
        let day1Start = calendar.startOfDay(for: day1Now)
        let day2Start = calendar.startOfDay(for: day2Now)
        var currentNow = day1Now
        let healthKit = MockHealthKitService()
        healthKit.stepsToReturn = 1_500
        let motion = MockMotionService()

        let service = StepTrackingService(
            healthKitService: healthKit,
            motionService: motion,
            healthAuthorization: HealthKitAuthorization(),
            goalService: GoalService(persistence: PersistenceController(inMemory: true)),
            badgeService: BadgeService(persistence: PersistenceController(inMemory: true)),
            dataStore: SharedDataStore(userDefaults: testDefaults.defaults),
            streakCalculator: MockStreakCalculator(result: StreakResult(count: 0, todayIncluded: false, streakStartDate: nil)),
            userDefaults: testDefaults.defaults,
            calculator: DailyStepCalculator(calendar: calendar),
            now: { currentNow },
            sendToWatch: { _ in }
        )

        await service.start()
        let day1LiveHandler = try #require(motion.liveUpdateHandlers.first)
        #expect(service.todaySteps == 1_500)
        #expect(motion.liveUpdateStartDates == [day1Start])

        currentNow = day2Now
        healthKit.stepsToReturn = 350
        await service.refreshTodayData()

        #expect(service.todaySteps == 350)
        #expect(motion.liveUpdateStartDates == [day1Start, day2Start])

        day1LiveHandler(PedometerSnapshot(steps: 9_999, distance: 7_500, floorsAscended: 10))
        #expect(service.todaySteps == 350)
    }

    @Test("Post-midnight weekly summary never merges yesterday's in-memory steps before or during daily refresh")
    func postMidnightWeeklySummaryDoesNotMergeYesterdaySteps() async throws {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let day1Now = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 23, minute: 59, second: 58))
        )
        let day2Now = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 0, minute: 5, second: 0))
        )
        let day2Start = calendar.startOfDay(for: day2Now)
        var currentNow = day1Now
        let healthKit = MockHealthKitService()
        healthKit.stepsToReturn = 4_200
        let motion = MockMotionService()

        let service = StepTrackingService(
            healthKitService: healthKit,
            motionService: motion,
            healthAuthorization: HealthKitAuthorization(),
            goalService: GoalService(persistence: PersistenceController(inMemory: true)),
            badgeService: BadgeService(persistence: PersistenceController(inMemory: true)),
            dataStore: SharedDataStore(userDefaults: testDefaults.defaults),
            streakCalculator: MockStreakCalculator(result: StreakResult(count: 0, todayIncluded: false, streakStartDate: nil)),
            userDefaults: testDefaults.defaults,
            calculator: DailyStepCalculator(calendar: calendar),
            now: { currentNow },
            sendToWatch: { _ in }
        )

        await service.start()
        #expect(service.todaySteps == 4_200)

        currentNow = day2Now
        healthKit.dailySummariesToReturn = [
            DailyStepSummary(date: day2Start, steps: 0, distance: 0, floors: 0, calories: 0, goal: 10_000)
        ]

        // Sub-case A: weekly refresh runs on Day 2 before daily refresh resets yesterday's totals.
        await service.refreshWeeklySummaries()
        #expect(service.weeklySummaries.first?.steps == 0)
        #expect(testDefaults.defaults.sharedStepData?.weeklySteps == [0])

        // Sub-case B: daily refresh starts on Day 2 and suspends on HealthKit while weekly refresh completes.
        let fetchEntered = ReproLatch()
        let releaseFetch = ReproLatch()
        healthKit.fetchStepsHandler = { _, _ in
            fetchEntered.signal()
            await releaseFetch.wait()
            return 25
        }

        let dailyRefresh = Task { await service.refreshTodayData() }
        await fetchEntered.wait()
        #expect(service.todaySteps == 0)

        await service.refreshWeeklySummaries()
        #expect(service.weeklySummaries.first?.steps == 0)
        #expect(testDefaults.defaults.sharedStepData?.weeklySteps == [0])

        releaseFetch.signal()
        await dailyRefresh.value
        #expect(service.todaySteps == 25)
    }

    @Test("Post-midnight rollover shifts yesterday's weekly snapshot before daily refresh completes")
    func postMidnightResetRollsStaleWeeklySnapshotForWidgetAndWatch() async throws {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let day0Start = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 0, minute: 0, second: 0))
        )
        let day1Now = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 23, minute: 59, second: 58))
        )
        let day1Start = calendar.startOfDay(for: day1Now)
        let day2Now = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 0, minute: 5, second: 0))
        )
        var currentNow = day1Now
        let healthKit = MockHealthKitService()
        healthKit.stepsToReturn = 4_200
        let motion = MockMotionService()
        var publishedSnapshots: [SharedStepData] = []

        let service = StepTrackingService(
            healthKitService: healthKit,
            motionService: motion,
            healthAuthorization: HealthKitAuthorization(),
            goalService: GoalService(persistence: PersistenceController(inMemory: true)),
            badgeService: BadgeService(persistence: PersistenceController(inMemory: true)),
            dataStore: SharedDataStore(userDefaults: testDefaults.defaults),
            streakCalculator: MockStreakCalculator(result: StreakResult(count: 0, todayIncluded: false, streakStartDate: nil)),
            userDefaults: testDefaults.defaults,
            calculator: DailyStepCalculator(calendar: calendar),
            now: { currentNow },
            sendToWatch: { publishedSnapshots.append($0) }
        )

        await service.start()
        healthKit.dailySummariesToReturn = [
            DailyStepSummary(date: day0Start, steps: 6_000, distance: 4_500, floors: 4, calories: 240, goal: 10_000),
            DailyStepSummary(date: day1Start, steps: 4_200, distance: 3_150, floors: 2, calories: 168, goal: 10_000)
        ]
        await service.refreshWeeklySummaries()
        #expect(testDefaults.defaults.sharedStepData?.weeklySteps == [6_000, 4_200])

        // Advance past midnight and start daily refresh BEFORE weekly summaries refresh runs.
        currentNow = day2Now
        let fetchEntered = ReproLatch()
        let releaseFetch = ReproLatch()
        healthKit.fetchStepsHandler = { _, _ in
            fetchEntered.signal()
            await releaseFetch.wait()
            return 25
        }

        let dailyRefresh = Task { await service.refreshTodayData() }
        await fetchEntered.wait()

        #expect(service.todaySteps == 0)
        #expect(service.weeklySummaries.map(\.steps) == [4_200, 0])
        #expect(testDefaults.defaults.sharedStepData?.weeklySteps == [4_200, 0])
        #expect(
            testDefaults.defaults.sharedStepData?
                .normalizedForRendering(at: day2Now, calendar: calendar)
                .weeklySteps == [4_200, 0]
        )
        #expect(publishedSnapshots.last?.weeklySteps == [4_200, 0])

        releaseFetch.signal()
        await dailyRefresh.value
        #expect(service.todaySteps == 25)
        #expect(testDefaults.defaults.sharedStepData?.weeklySteps == [4_200, 0])
    }

    @Test("Pre-midnight weekly refresh returning after midnight rollover never overwrites rolled weekly snapshot")
    func preMidnightWeeklySummaryDoesNotOverwriteMidnightRollover() async throws {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let day0Start = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 0, minute: 0, second: 0))
        )
        let day1Now = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 23, minute: 59, second: 58))
        )
        let day1Start = calendar.startOfDay(for: day1Now)
        let day2Now = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 0, minute: 5, second: 0))
        )
        var currentNow = day1Now
        let healthKit = MockHealthKitService()
        healthKit.stepsToReturn = 4_200
        let motion = MockMotionService()

        let service = StepTrackingService(
            healthKitService: healthKit,
            motionService: motion,
            healthAuthorization: HealthKitAuthorization(),
            goalService: GoalService(persistence: PersistenceController(inMemory: true)),
            badgeService: BadgeService(persistence: PersistenceController(inMemory: true)),
            dataStore: SharedDataStore(userDefaults: testDefaults.defaults),
            streakCalculator: MockStreakCalculator(result: StreakResult(count: 0, todayIncluded: false, streakStartDate: nil)),
            userDefaults: testDefaults.defaults,
            calculator: DailyStepCalculator(calendar: calendar),
            now: { currentNow },
            sendToWatch: { _ in }
        )

        await service.start()
        let initialSummaries = [
            DailyStepSummary(date: day0Start, steps: 6_000, distance: 4_500, floors: 4, calories: 240, goal: 10_000),
            DailyStepSummary(date: day1Start, steps: 4_200, distance: 3_150, floors: 2, calories: 168, goal: 10_000)
        ]
        healthKit.dailySummariesToReturn = initialSummaries
        await service.refreshWeeklySummaries()
        #expect(testDefaults.defaults.sharedStepData?.weeklySteps == [6_000, 4_200])

        // Suspend a pre-midnight weekly query on Day 1.
        let weeklyEntered = ReproLatch()
        let releaseWeekly = ReproLatch()
        healthKit.fetchDailySummariesHandler = { _ in
            weeklyEntered.signal()
            await releaseWeekly.wait()
            return initialSummaries
        }

        let staleWeeklyTask = Task { await service.refreshWeeklySummaries() }
        await weeklyEntered.wait()

        // Cross midnight and roll Today forward before the suspended weekly query completes.
        currentNow = day2Now
        healthKit.stepsToReturn = 25
        await service.refreshTodayData()

        #expect(service.weeklySummaries.map(\.steps) == [4_200, 0])
        #expect(testDefaults.defaults.sharedStepData?.weeklySteps == [4_200, 0])

        releaseWeekly.signal()
        _ = await staleWeeklyTask.value

        #expect(service.weeklySummaries.map(\.steps) == [4_200, 0])
        #expect(testDefaults.defaults.sharedStepData?.weeklySteps == [4_200, 0])
        #expect(
            testDefaults.defaults.sharedStepData?
                .normalizedForRendering(at: day2Now, calendar: calendar)
                .weeklySteps == [4_200, 0]
        )
    }

    @Test("Post-midnight weekly refresh survives a concurrent Today rollover")
    func postMidnightWeeklySummarySurvivesTodayRollover() async throws {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let day0Start = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 0, minute: 0, second: 0))
        )
        let day1Now = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 23, minute: 59, second: 58))
        )
        let day1Start = calendar.startOfDay(for: day1Now)
        let day2Now = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 0, minute: 5, second: 0))
        )
        let day2Start = calendar.startOfDay(for: day2Now)
        var currentNow = day1Now
        let healthKit = MockHealthKitService()
        healthKit.stepsToReturn = 4_200
        let motion = MockMotionService()

        let service = StepTrackingService(
            healthKitService: healthKit,
            motionService: motion,
            healthAuthorization: HealthKitAuthorization(),
            goalService: GoalService(persistence: PersistenceController(inMemory: true)),
            badgeService: BadgeService(persistence: PersistenceController(inMemory: true)),
            dataStore: SharedDataStore(userDefaults: testDefaults.defaults),
            streakCalculator: MockStreakCalculator(result: StreakResult(count: 0, todayIncluded: false, streakStartDate: nil)),
            userDefaults: testDefaults.defaults,
            calculator: DailyStepCalculator(calendar: calendar),
            now: { currentNow },
            sendToWatch: { _ in }
        )

        await service.start()
        healthKit.dailySummariesToReturn = [
            DailyStepSummary(date: day0Start, steps: 6_000, distance: 4_500, floors: 4, calories: 240, goal: 10_000),
            DailyStepSummary(date: day1Start, steps: 4_200, distance: 3_150, floors: 2, calories: 168, goal: 10_000)
        ]
        await service.refreshWeeklySummaries()
        #expect(testDefaults.defaults.sharedStepData?.weeklySteps == [6_000, 4_200])

        // Advance past midnight while Today still holds Day 1 totals, and start a valid Day 2 weekly query.
        currentNow = day2Now
        let postMidnightSummaries = [
            DailyStepSummary(date: day1Start, steps: 4_200, distance: 3_150, floors: 2, calories: 168, goal: 10_000),
            DailyStepSummary(date: day2Start, steps: 180, distance: 135, floors: 0, calories: 7, goal: 10_000)
        ]
        let weeklyEntered = ReproLatch()
        let releaseWeekly = ReproLatch()
        healthKit.fetchDailySummariesHandler = { _ in
            weeklyEntered.signal()
            await releaseWeekly.wait()
            return postMidnightSummaries
        }

        let postMidnightWeekly = Task { await service.refreshWeeklySummaries() }
        await weeklyEntered.wait()

        // Today triggers rollover while the post-midnight weekly query is suspended.
        healthKit.stepsToReturn = 180
        await service.refreshTodayData()
        #expect(service.weeklySummaries.map(\.steps) == [4_200, 0])

        releaseWeekly.signal()
        _ = await postMidnightWeekly.value

        #expect(service.weeklySummaries.map(\.steps) == [4_200, 180])
        #expect(testDefaults.defaults.sharedStepData?.weeklySteps == [4_200, 180])
    }

    @Test("TipJar reconcilePurchaseAttempt never clobbers a verified transaction settled mid-await")
    func tipJarReconcileDoesNotClobberMidFlightSuccess() async throws {
        let suiteName = "TipJarRaceRepro.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: "TipJarStore.pendingPurchase")
        defaults.set("attempting", forKey: "TipJarStore.pendingPurchasePhase")

        let driver = SuspendingReconcileTipJarDriver()
        let probe = TipJarRaceProbe()
        let store = TipJarStore(
            driver: driver,
            maxRetryAttempts: 1,
            initialRetryDelay: .nanoseconds(1),
            pendingPurchaseDefaults: defaults,
            onTransactionEventHandled: { probe.events.append($0) }
        )

        let loadTask = Task { await store.loadProduct() }
        await driver.waitUntilReconcileCheckEntered()

        // StoreKit delivers the verified tip while reconcilePurchaseAttempt is suspended.
        await driver.yield(.tipDelivered(transactionID: "tx-race-1"))
        try await waitForRaceCondition { probe.events.contains(.tipDelivered(transactionID: "tx-race-1")) }
        #expect(store.purchaseState == .success)

        // Old reconcile resumes with stale `false` result — must NOT clobber `.success` to `.idle`!
        await driver.resumeReconcile(hasUnfinished: false)
        await loadTask.value

        #expect(store.purchaseState == .success)
    }

    @Test("Concurrent HealthKitSyncService pull-to-refresh calls serialize and never insert duplicate DailyStepRecord rows")
    func concurrentHealthKitSyncCreatesNoDuplicateDailyRecords() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.mainContext
        let goalService = GoalService(persistence: persistence)
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }
        testDefaults.defaults.set(true, forKey: AppConstants.UserDefaultsKeys.healthKitSyncEnabled)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let day = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28)))
        let entered = ReproLatch()
        let secondQueued = ReproLatch()
        let release = ReproLatch()
        let healthKit = OverlappingSyncHealthKitService(
            day: day,
            onFetch: { callIndex in
                if callIndex == 1 {
                    entered.signal()
                    await release.wait()
                }
            }
        )
        let service = HealthKitSyncService(
            healthKitService: healthKit,
            modelContext: context,
            goalService: goalService,
            userDefaults: testDefaults.defaults,
            calendar: calendar,
            now: { day }
        )
        var enterCount = 0
        service.onEnterSerialized = {
            enterCount += 1
            if enterCount == 2 {
                secondQueued.signal()
            }
        }

        let first = Task { try await service.performPullToRefresh() }
        let firstEntered = await entered.wait()
        #expect(firstEntered)
        let second = Task { try await service.performPullToRefresh() }
        let didQueueSecond = await secondQueued.wait()
        #expect(didQueueSecond)
        release.signal()
        try await first.value
        try await second.value

        let records = try context.fetch(FetchDescriptor<DailyStepRecord>())
        #expect(enterCount == 2)
        #expect(healthKit.maxConcurrentFetches == 1)
        #expect(records.count == 1)
    }
}

@MainActor
private final class OverlappingSyncHealthKitService: HealthKitServiceProtocol {
    private let day: Date
    private let onFetch: @MainActor (Int) async -> Void
    private var activeFetches = 0
    private var fetchCount = 0
    private(set) var maxConcurrentFetches = 0

    init(day: Date, onFetch: @escaping @MainActor (Int) async -> Void) {
        self.day = day
        self.onFetch = onFetch
    }

    func requestAuthorization() async throws {}
    func fetchTodaySteps() async throws -> Int { 0 }
    func fetchSteps(from _: Date, to _: Date) async throws -> Int { 0 }
    func fetchWheelchairPushes(from _: Date, to _: Date) async throws -> Int { 0 }
    func fetchDistance(from _: Date, to _: Date) async throws -> Double { 0 }
    func fetchWheelchairDistance(from _: Date, to _: Date) async throws -> Double { 0 }
    func fetchFloors(from _: Date, to _: Date) async throws -> Int { 0 }
    func fetchLatestHeartRateSample(from _: Date, to _: Date) async throws -> HeartRateSample? { nil }
    func fetchDailySummaries(
        days _: Int, activityMode _: ActivityTrackingMode, distanceMode _: DistanceEstimationMode,
        manualStepLength _: Double, dailyGoal _: Int
    ) async throws -> [DailyStepSummary] { [] }
    func fetchDailySummaries(
        from _: Date, to _: Date, activityMode _: ActivityTrackingMode,
        distanceMode _: DistanceEstimationMode, manualStepLength _: Double, dailyGoal: Int
    ) async throws -> [DailyStepSummary] {
        fetchCount += 1
        let index = fetchCount
        activeFetches += 1
        maxConcurrentFetches = max(maxConcurrentFetches, activeFetches)
        defer { activeFetches -= 1 }
        await onFetch(index)
        return [DailyStepSummary(date: day, steps: 4_000 + index, distance: 3_000, floors: 2, calories: 160, goal: dailyGoal)]
    }
    func saveWorkout(_: WorkoutSession) async throws -> HealthKitWorkoutSaveOutcome {
        .exported(UUID())
    }
}

@MainActor
private final class SuspendingUpdateLiveActivityManager: LiveActivityManaging {
    var suspendNextUpdate = false
    private(set) var updates: [(steps: Int, distance: Double, calories: Double)] = []
    private var updateEnteredContinuation: CheckedContinuation<Void, Never>?
    private var updateGate: CheckedContinuation<Void, Never>?
    private var entered = false

    func start(type _: WorkoutType) {}

    func update(steps: Int, distance: Double, calories: Double) async {
        updates.append((steps, distance, calories))
        if suspendNextUpdate {
            suspendNextUpdate = false
            entered = true
            updateEnteredContinuation?.resume()
            updateEnteredContinuation = nil
            await withCheckedContinuation { updateGate = $0 }
        }
    }

    func end(discarded _: Bool) async {}

    func waitUntilUpdateEntered() async {
        if entered { return }
        await withCheckedContinuation { updateEnteredContinuation = $0 }
    }

    func resumeSuspendedUpdate() {
        updateGate?.resume()
        updateGate = nil
    }
}

private actor SuspendingReconcileTipJarDriver: TipJarDriver {
    nonisolated let canMakePayments = true
    private var continuation: AsyncStream<TipJarTransactionEvent>.Continuation?
    private var reconcileEnteredContinuation: CheckedContinuation<Void, Never>?
    private var reconcileGate: CheckedContinuation<Bool, Never>?
    private var enteredReconcile = false

    func loadProduct() async throws -> TipJarStore.TipJarProduct? {
        TipJarStore.TipJarProduct(id: AppConstants.TipJar.productID, displayPrice: "$1.99")
    }

    func purchase() async throws -> TipJarPurchaseOutcome { .cancelled }

    func finish(transactionID _: String) async {}

    func hasVerifiedUnfinishedTransaction(productID _: String) async -> Bool {
        enteredReconcile = true
        reconcileEnteredContinuation?.resume()
        reconcileEnteredContinuation = nil
        return await withCheckedContinuation { reconcileGate = $0 }
    }

    func transactionEvents() -> AsyncStream<TipJarTransactionEvent> {
        AsyncStream { continuation in
            self.continuation = continuation
        }
    }

    func yield(_ event: TipJarTransactionEvent) {
        continuation?.yield(event)
    }

    func waitUntilReconcileCheckEntered() async {
        if enteredReconcile { return }
        await withCheckedContinuation { reconcileEnteredContinuation = $0 }
    }

    func resumeReconcile(hasUnfinished: Bool) {
        reconcileGate?.resume(returning: hasUnfinished)
        reconcileGate = nil
    }
}

@MainActor
private final class TipJarRaceProbe {
    var events: [TipJarTransactionEvent] = []
}

@MainActor
private final class ReproLatch {
    private var signaled = false

    func signal() {
        signaled = true
    }

    @discardableResult
    func wait(timeout: Duration = .seconds(5)) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !signaled {
            if clock.now >= deadline { return false }
            await Task.yield()
        }
        return true
    }
}

@MainActor
private func waitForRaceCondition(condition: @MainActor () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(2))
    while !condition() {
        if clock.now >= deadline {
            Issue.record("Timed out waiting for condition")
            return
        }
        await Task.yield()
    }
}

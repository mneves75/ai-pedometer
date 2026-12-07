import Darwin
import Foundation
import Testing

@testable import AIPedometer

private func threadCPUTimeNanoseconds() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
}

private func medianMilliseconds(_ samplesNs: [UInt64]) -> Double {
    let sorted = samplesNs.sorted()
    guard !sorted.isEmpty else { return 0 }
    return Double(sorted[sorted.count / 2]) / 1_000_000.0
}

@Suite("Hillclimb runtime and wire-byte benchmarks", .serialized)
@MainActor
struct HillclimbRuntimeBenchmarks {
    @Test("Measure Tier A cold-start + Tier B CPU hot paths + Watch wire bytes")
    func measureAllWorkloads() async throws {
        let runs = 15

        // 1. Cold Start + 5 Steady Refreshes + 10 Pedometer Ticks -> Wire Bytes & Work Count
        var coldStartFetchSteps = 0
        var coldStartAuth = 0
        var coldStartStreak = 0
        var coldStartWatchSends = 0
        var sessionWireBytes = 0
        var sessionSendCount = 0

        let wireDefaults = TestUserDefaults()
        defer { wireDefaults.reset() }

        let rig = HillclimbLaunchRig()
        let wireCounter = WireByteAccumulator(encoder: JSONEncoder(), defaults: wireDefaults.defaults, senderID: UUID())
        let persistence = PersistenceController(inMemory: true)
        let trackingDefaults = TestUserDefaults()
        defer { trackingDefaults.reset() }
        trackingDefaults.defaults.set(true, forKey: AppConstants.UserDefaultsKeys.onboardingCompleted)

        let healthKit = MockHealthKitService()
        healthKit.stepsToReturn = 6_543
        healthKit.distanceToReturn = 4_321
        healthKit.floorsToReturn = 3
        let motion = MockMotionService()
        let streak = MockStreakCalculator(result: StreakResult(count: 4, todayIncluded: true, streakStartDate: nil))
        let store = SharedDataStore(userDefaults: trackingDefaults.defaults, coalescingInterval: 5, scheduleFlush: { _, _ in })
        var clockNow = Date(timeIntervalSince1970: 1_780_000_000)

        let service = StepTrackingService(
            healthKitService: healthKit,
            motionService: motion,
            healthAuthorization: HealthKitAuthorization(),
            goalService: GoalService(persistence: persistence),
            badgeService: BadgeService(persistence: persistence),
            dataStore: store,
            streakCalculator: streak,
            userDefaults: trackingDefaults.defaults,
            now: { clockNow },
            sendToWatch: { shared in
                wireCounter.record(shared: shared, now: clockNow)
            }
        )
        let coordinators = AppLaunchWiring.makeCoordinators(
            trackingService: service,
            isTesting: { false },
            isOnboardingCompleted: { true },
            refreshHealthAuthorization: {},
            refreshMotionAuthorization: {},
            scheduleAppRefresh: {},
            startWatchSync: {},
            performAutomaticSync: { false },
            refreshAIAvailability: {},
            refreshCoachSession: {},
            clearInsightCacheIfNeeded: {}
        )

        let dashboardTask = Task { @MainActor in await service.refreshForDashboardAppearance() }
        await coordinators.startup.startIfNeeded(onboardingCompleted: true)
        await coordinators.lifecycle.handleStartupCompletion(scenePhase: .active)
        await dashboardTask.value

        // 5 unchanged steady-state refreshes (same step count on same day, spaced 60s apart)
        for _ in 0..<5 {
            clockNow = clockNow.addingTimeInterval(60)
            await service.refreshTodayData()
        }

        // 10 live pedometer ticks (+1 step every 200ms)
        for tick in 1...10 {
            clockNow = clockNow.addingTimeInterval(0.2)
            motion.liveUpdateHandler?(PedometerSnapshot(steps: tick, distance: Double(tick) * 0.75, floorsAscended: 0))
        }

        sessionWireBytes = wireCounter.totalWireBytes
        sessionSendCount = wireCounter.sendCallCount

        let coldMetrics = await rig.coldStart()
        coldStartFetchSteps = coldMetrics.fetchSteps
        coldStartAuth = coldMetrics.authRefreshes + coldMetrics.authRequests
        coldStartStreak = coldMetrics.streakRuns
        coldStartWatchSends = coldMetrics.watchSends

        // 2. Formatters hot path
        let usMetric = Locale(identifier: "en_US@measure=metric")
        var formatSamples: [UInt64] = []
        var formatSink = 0
        for _ in 0..<runs {
            let t0 = threadCPUTimeNanoseconds()
            for idx in 0..<500 {
                let d = Formatters.distanceString(meters: Double(400 + idx * 7), locale: usMetric)
                let e = Formatters.elevationString(meters: Double(idx % 120), locale: usMetric)
                let s = Formatters.stepLengthString(meters: 0.76, locale: usMetric)
                formatSink &+= d.utf8.count &+ e.utf8.count &+ s.utf8.count
            }
            formatSamples.append(threadCPUTimeNanoseconds() - t0)
        }

        // 3. TrainingPlanRecord weeklyTargets hot path
        let targets = (1...8).map { week in
            WeeklyTarget(
                weekNumber: week,
                dailyStepTarget: 6_000 + week * 500,
                activeDaysRequired: 5,
                focusTip: "Week \(week) focus"
            )
        }
        let record = TrainingPlanRecord()
        record.status = TrainingPlanRecord.PlanStatus.active.rawValue
        record.weeklyTargets = targets
        var planSamples: [UInt64] = []
        var planSink = 0
        for _ in 0..<runs {
            let t0 = threadCPUTimeNanoseconds()
            for _ in 0..<400 {
                let valid = record.hasValidPlanData
                let cur = record.currentWeekTarget?.dailyStepTarget ?? 0
                let cnt = record.weeklyTargets.count
                planSink &+= (valid ? 1 : 0) &+ cur &+ cnt
            }
            planSamples.append(threadCPUTimeNanoseconds() - t0)
        }

        // 4. DailyStepSummary date formatting hot path
        let baseDay = Date(timeIntervalSince1970: 1_780_000_000)
        let summaries = (0..<7).map { offset in
            DailyStepSummary(
                date: baseDay.addingTimeInterval(Double(-offset * 86_400)),
                steps: 7_500 + offset * 200,
                distance: 5_200,
                floors: 4,
                calories: 310,
                goal: 10_000
            )
        }
        var dateSamples: [UInt64] = []
        var dateSink = 0
        for _ in 0..<runs {
            let t0 = threadCPUTimeNanoseconds()
            for _ in 0..<300 {
                for summary in summaries {
                    dateSink &+= summary.dateString.utf8.count &+ summary.dayName.utf8.count
                }
            }
            dateSamples.append(threadCPUTimeNanoseconds() - t0)
        }

        // 5. Markdown renderer (non-HTML prose hot path)
        let renderer = AttributedStringRenderer()
        let plainDoc = try AIChatMarkdown.parseDocument(
            from: "Great steady pace today with 7,450 steps and a 4-day streak ahead of target."
        )
        var mdSamples: [UInt64] = []
        var mdSink = 0
        for _ in 0..<runs {
            let t0 = threadCPUTimeNanoseconds()
            for _ in 0..<300 {
                let out = renderer.render(plainDoc, style: AIChatMarkdown.style)
                mdSink &+= out.characters.count
            }
            mdSamples.append(threadCPUTimeNanoseconds() - t0)
        }

        // 6. HealthKitDataTool call latency
        let toolHK = MockHealthKitService()
        toolHK.dailySummariesToReturn = summaries
        let toolGoal = GoalService(persistence: PersistenceController(inMemory: true))
        let toolDefaults = TestUserDefaults()
        defer { toolDefaults.reset() }
        let tool = HealthKitDataTool(
            healthKitService: toolHK,
            goalService: toolGoal,
            userDefaultsSuiteName: toolDefaults.suiteName
        )
        var toolSamples: [UInt64] = []
        var toolSink = 0
        for _ in 0..<runs {
            let t0 = threadCPUTimeNanoseconds()
            for _ in 0..<40 {
                let txt = try await tool.call(arguments: HealthKitDataTool.Arguments(days: 7))
                toolSink &+= txt.utf8.count
            }
            toolSamples.append(threadCPUTimeNanoseconds() - t0)
        }

        #expect(formatSink > 0 && planSink > 0 && dateSink > 0 && mdSink > 0 && toolSink > 0)

        let payload: [String: Any] = [
            "cold_fetch_steps": coldStartFetchSteps,
            "cold_auth": coldStartAuth,
            "cold_streak": coldStartStreak,
            "cold_watch_sends": coldStartWatchSends,
            "session_watch_sends": sessionSendCount,
            "session_wire_bytes": sessionWireBytes,
            "formatters_ms": (medianMilliseconds(formatSamples) * 1000).rounded() / 1000,
            "plan_decode_ms": (medianMilliseconds(planSamples) * 1000).rounded() / 1000,
            "summary_dates_ms": (medianMilliseconds(dateSamples) * 1000).rounded() / 1000,
            "markdown_plain_ms": (medianMilliseconds(mdSamples) * 1000).rounded() / 1000,
            "healthkit_tool_ms": (medianMilliseconds(toolSamples) * 1000).rounded() / 1000
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let jsonString = String(decoding: jsonData, as: UTF8.self)
        print("HILLCLIMB_RUNTIME \(jsonString)")
    }
}

@MainActor
private final class WireByteAccumulator {
    let encoder: JSONEncoder
    let defaults: UserDefaults
    var senderID: UUID
    private var revision: UInt64 = 0
    private(set) var sendCallCount = 0
    private(set) var totalWireBytes = 0

    init(encoder: JSONEncoder, defaults: UserDefaults, senderID: UUID) {
        self.encoder = encoder
        self.defaults = defaults
        self.senderID = senderID
    }

    func record(shared: SharedStepData, now: Date) {
        sendCallCount += 1
        revision += 1
        let payload = WatchPayload(
            senderID: senderID,
            revision: revision,
            todaySteps: shared.todaySteps,
            goalSteps: shared.goalSteps,
            goalProgress: shared.goalProgress,
            currentStreak: shared.currentStreak,
            lastUpdated: shared.lastUpdated,
            weeklySteps: shared.weeklySteps,
            sentAt: now,
            activityMode: shared.activityMode
        )
        guard let data = try? encoder.encode(payload) else { return }
        totalWireBytes += data.count
    }
}

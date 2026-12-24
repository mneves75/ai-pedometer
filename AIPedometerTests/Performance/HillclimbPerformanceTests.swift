import Foundation
import Testing

@testable import AIPedometer

// Hillclimb Tier A harness: deterministic work counters for the launch, resume and Dashboard
// re-appearance paths, driven through the production `AppLaunchWiring` with mock HealthKit and
// motion services. Each workload emits one JSON line (stdout and `HILLCLIMB_OUT`, set through
// `TEST_RUNNER_HILLCLIMB_OUT`). Ratcheting ceilings live in `HillclimbBudgetTests.swift`.

struct HillclimbLaunchMetrics: Equatable {
    var fetchSteps = 0
    var authRefreshes = 0
    var authRequests = 0
    var streakRuns = 0
    var dailySummaryFetches = 0
    var appGroupWrites = 0
    var watchSends = 0
    var maxConcurrentFetchSteps = 0
    var errorCount = 0

    var workCount: Int {
        fetchSteps + authRefreshes + authRequests + streakRuns + dailySummaryFetches + appGroupWrites + watchSends
    }

    func delta(since earlier: HillclimbLaunchMetrics) -> HillclimbLaunchMetrics {
        HillclimbLaunchMetrics(
            fetchSteps: fetchSteps - earlier.fetchSteps,
            authRefreshes: authRefreshes - earlier.authRefreshes,
            authRequests: authRequests - earlier.authRequests,
            streakRuns: streakRuns - earlier.streakRuns,
            dailySummaryFetches: dailySummaryFetches - earlier.dailySummaryFetches,
            appGroupWrites: appGroupWrites - earlier.appGroupWrites,
            watchSends: watchSends - earlier.watchSends,
            maxConcurrentFetchSteps: maxConcurrentFetchSteps,
            errorCount: errorCount - earlier.errorCount
        )
    }

    var fields: [String: Int] {
        [
            "fetch_steps": fetchSteps,
            "auth_refreshes": authRefreshes,
            "auth_requests": authRequests,
            "streak_runs": streakRuns,
            "daily_summary_fetches": dailySummaryFetches,
            "app_group_writes": appGroupWrites,
            "watch_sends": watchSends,
            "max_concurrent_fetch_steps": maxConcurrentFetchSteps,
            "work_count": workCount,
            "error_count": errorCount,
        ]
    }
}

@MainActor
final class HillclimbLaunchRig {
    static let expectedSteps = 6_543

    let defaults = TestUserDefaults()
    let healthKit = MockHealthKitService()
    let motion = MockMotionService()
    let streak = MockStreakCalculator(result: StreakResult(count: 4, todayIncluded: true, streakStartDate: nil))
    let dataStore: SharedDataStore
    let service: StepTrackingService
    let coordinators: AppLaunchWiring.Coordinators
    private let counters: Counters

    @MainActor
    private final class Counters {
        var authRefreshes = 0
        private(set) var watchSends = 0
        private var lastWatchSend: (at: Date, data: SharedStepData)?

        /// Counts what reaches the watch: `WatchSyncService` owns the only throttle, so ask it.
        func offerToWatch(_ data: SharedStepData) {
            let now = Date.now
            guard WatchSyncService.shouldSendReachableMessage(
                lastSentAt: lastWatchSend?.at, lastSentData: lastWatchSend?.data, newData: data, now: now
            ) else { return }
            lastWatchSend = (now, data)
            watchSends += 1
        }
    }

    init() {
        healthKit.stepsToReturn = Self.expectedSteps
        healthKit.distanceToReturn = 4_321
        healthKit.floorsToReturn = 3
        healthKit.fetchStepsYieldCount = 2
        defaults.defaults.set(true, forKey: AppConstants.UserDefaultsKeys.onboardingCompleted)

        let persistence = PersistenceController(inMemory: true)
        // Production coalescing interval (AIPedometerApp); the deferred flush never fires inside a
        // workload, so only policy-driven and explicit flushes persist.
        let store = SharedDataStore(userDefaults: defaults.defaults, coalescingInterval: 5, scheduleFlush: { _, _ in })
        dataStore = store
        let counters = Counters()
        self.counters = counters
        let trackingService = StepTrackingService(
            healthKitService: healthKit,
            motionService: motion,
            healthAuthorization: HealthKitAuthorization(),
            goalService: GoalService(persistence: persistence),
            badgeService: BadgeService(persistence: persistence),
            dataStore: store,
            streakCalculator: streak,
            userDefaults: defaults.defaults,
            sendToWatch: { counters.offerToWatch($0) }
        )
        service = trackingService
        coordinators = AppLaunchWiring.makeCoordinators(
            trackingService: trackingService,
            isTesting: { false },
            isOnboardingCompleted: { true },
            refreshHealthAuthorization: { counters.authRefreshes += 1 },
            refreshMotionAuthorization: {},
            scheduleAppRefresh: {},
            startWatchSync: {},
            performAutomaticSync: { false },
            refreshAIAvailability: {},
            refreshCoachSession: {},
            clearInsightCacheIfNeeded: {}
        )
    }

    var snapshot: HillclimbLaunchMetrics {
        HillclimbLaunchMetrics(
            fetchSteps: healthKit.fetchStepsCallCount,
            authRefreshes: counters.authRefreshes,
            authRequests: healthKit.requestAuthorizationCallCount,
            streakRuns: streak.callCount,
            dailySummaryFetches: healthKit.fetchDailySummariesCallCount,
            appGroupWrites: dataStore.persistedWriteCount,
            watchSends: counters.watchSends,
            maxConcurrentFetchSteps: healthKit.maxConcurrentFetchSteps,
            errorCount: semanticErrors
        )
    }

    private var semanticErrors: Int {
        var errors = 0
        if service.todaySteps != Self.expectedSteps { errors += 1 }
        if service.currentStreak != 4 { errors += 1 }
        if healthKit.maxConcurrentFetchSteps > 1 { errors += 1 }
        return errors
    }

    /// Cold launch with onboarding done and the scene already active. The Dashboard `.task`
    /// starts alongside the app-level startup task, as it does when `RootView` first appears.
    func coldStart() async -> HillclimbLaunchMetrics {
        let dashboard = Task { @MainActor in await service.refreshForDashboardAppearance() }
        await coordinators.startup.startIfNeeded(onboardingCompleted: true)
        await coordinators.lifecycle.handleStartupCompletion(scenePhase: .active)
        await dashboard.value
        return snapshot
    }

    /// Foreground resume with unchanged HealthKit data.
    func resume() async -> HillclimbLaunchMetrics {
        let before = snapshot
        await coordinators.lifecycle.handle(scenePhase: .inactive)
        await coordinators.lifecycle.handle(scenePhase: .background)
        await coordinators.lifecycle.handle(scenePhase: .inactive)
        await coordinators.lifecycle.handle(scenePhase: .active)
        return snapshot.delta(since: before)
    }

    /// Returning to the Dashboard tab right after launch re-runs its `.task`.
    func dashboardReappear() async -> HillclimbLaunchMetrics {
        let before = snapshot
        await service.refreshForDashboardAppearance()
        return snapshot.delta(since: before)
    }
}

enum HillclimbMetricSink {
    static func emit(_ workload: String, _ fields: [String: Int]) {
        var object: [String: Any] = fields
        object["workload"] = workload
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else { return }
        print("HILLCLIMB \(line)")
        guard let path = ProcessInfo.processInfo.environment["HILLCLIMB_OUT"], !path.isEmpty else { return }
        let lineData = Data((line + "\n").utf8)
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(lineData)
            handle.closeFile()
        } else {
            FileManager.default.createFile(atPath: path, contents: lineData)
        }
    }
}

@Suite("Hillclimb performance harness", .serialized)
@MainActor
struct HillclimbPerformanceTests {
    @Test("W01 cold start work")
    func coldStart() async {
        let rig = HillclimbLaunchRig()
        let metrics = await rig.coldStart()
        HillclimbMetricSink.emit("W01_cold_start", metrics.fields)
        #expect(metrics.errorCount == 0)
        #expect(metrics.maxConcurrentFetchSteps == 1)
        #expect(metrics.fetchSteps >= 1)
        #expect(metrics.streakRuns >= 1)
        #expect(rig.service.todaySteps == HillclimbLaunchRig.expectedSteps)
    }

    @Test("W02 foreground resume work")
    func resume() async {
        let rig = HillclimbLaunchRig()
        _ = await rig.coldStart()
        let metrics = await rig.resume()
        HillclimbMetricSink.emit("W02_resume", metrics.fields)
        #expect(metrics.errorCount == 0)
        #expect(metrics.maxConcurrentFetchSteps == 1)
        #expect(metrics.fetchSteps >= 1)
        #expect(metrics.authRefreshes >= 1)
    }

    @Test("W03 Dashboard re-appearance work")
    func dashboardReappear() async {
        let rig = HillclimbLaunchRig()
        _ = await rig.coldStart()
        let metrics = await rig.dashboardReappear()
        HillclimbMetricSink.emit("W03_dashboard_reappear", metrics.fields)
        #expect(metrics.errorCount == 0)
        #expect(metrics.fetchSteps >= 1)
        #expect(rig.service.todaySteps == HillclimbLaunchRig.expectedSteps)
    }

    @Test("Dashboard re-appearance refreshes changed HealthKit step count")
    func dashboardReappearAppliesUpdatedSteps() async {
        let rig = HillclimbLaunchRig()
        _ = await rig.coldStart()
        let updatedSteps = HillclimbLaunchRig.expectedSteps + 250
        rig.healthKit.stepsToReturn = updatedSteps
        let metrics = await rig.dashboardReappear()
        #expect(metrics.fetchSteps >= 1)
        #expect(rig.service.todaySteps == updatedSteps)
    }
}

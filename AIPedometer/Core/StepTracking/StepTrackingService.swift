import Foundation
import Observation

#if canImport(WidgetKit)
import WidgetKit
#endif

@MainActor
protocol StepTrackingServiceProtocol: AnyObject {
    func refreshTodayData() async
    func flushSharedData()
}

@Observable
@MainActor
final class StepTrackingService: StepTrackingServiceProtocol {
    private struct LiveStepBaseline: Sendable {
        let dayStart: Date
        let stepsOffset: Int
        let distanceOffset: Double
        let floorsOffset: Int
    }

    private struct LiveBaselineSeed: Sendable {
        let dayStart: Date
        let steps: Int
        let distance: Double
        let floors: Int
    }

    private let healthKitService: any HealthKitServiceProtocol
    private let motionService: any MotionServiceProtocol
    private let goalService: GoalService
    private let badgeService: BadgeService
    private let dataStore: SharedDataStore
    private let streakCalculator: any StreakCalculating
    private let userDefaults: UserDefaults
    @ObservationIgnored private let healthAuthorization: HealthKitAuthorization
    private let calculator: DailyStepCalculator
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let sendToWatch: @MainActor (SharedStepData) -> Void
    @ObservationIgnored private var activitySettings: ActivitySettings
    @ObservationIgnored private var liveBaseline: LiveStepBaseline?
    @ObservationIgnored private var pendingBaseline: LiveBaselineSeed?
    @ObservationIgnored private var lastLiveSnapshot: PedometerSnapshot?
    @ObservationIgnored private var liveSnapshotDayStart: Date?
    @ObservationIgnored private var liveStreamDayStart: Date?
    @ObservationIgnored private var lastWidgetReloadAt: Date?
    @ObservationIgnored private var lastWidgetReloadSteps: Int?
    @ObservationIgnored private var lastWidgetReloadMode: ActivityTrackingMode?
    @ObservationIgnored private var lastWatchSentData: SharedStepData?
    @ObservationIgnored private var lastWatchSentAt: Date?
    @ObservationIgnored private var refreshChain: Task<Void, Never>?
    @ObservationIgnored private var liveStreamGeneration = 0
    @ObservationIgnored private var streakRefreshGeneration = 0
    @ObservationIgnored private var weeklyRefreshGeneration = 0
    @ObservationIgnored private var isRefreshInFlight = false
    @ObservationIgnored private var refreshInFlightActivityMode: ActivityTrackingMode?
    @ObservationIgnored private var formalInitialDayStart: Date?
    @ObservationIgnored private var formalCapturedStartOfDay: Date?
    @ObservationIgnored private var formalCapturedMode: ActivityTrackingMode?
    @ObservationIgnored var formalTraceObserver: (@MainActor @Sendable (FormalTraceObservation) -> Void)?

    private(set) var todaySteps: Int = 0
    private(set) var todayDistance: Double = 0
    private(set) var todayFloors: Int = 0
    private(set) var todayCalories: Double = 0
    private(set) var todayHeartRateSample: HeartRateSample?

    /// Convenience for callers that only want the BPM value (e.g. AI prompts). Kept as a
    /// computed property so the `Observable` macro still observes through the underlying
    /// `todayHeartRateSample` storage.
    var todayHeartRateBPM: Double? {
        todayHeartRateSample?.bpm
    }
    private(set) var currentGoal: Int = AppConstants.defaultDailyGoal
    private(set) var currentStreak: Int = 0
    private(set) var lastUpdated: Date = .now
    private(set) var weeklySummaries: [DailyStepSummary] = []
    private(set) var isUsingMotionFallback: Bool = false

    init(
        healthKitService: any HealthKitServiceProtocol,
        motionService: any MotionServiceProtocol,
        healthAuthorization: HealthKitAuthorization,
        goalService: GoalService,
        badgeService: BadgeService,
        dataStore: SharedDataStore,
        streakCalculator: any StreakCalculating,
        userDefaults: UserDefaults = .standard,
        calculator: DailyStepCalculator = DailyStepCalculator(),
        now: @escaping @MainActor () -> Date = { .now },
        sendToWatch: @escaping @MainActor (SharedStepData) -> Void = { WatchSyncService.shared.send(stepData: $0) }
    ) {
        self.healthKitService = healthKitService
        self.motionService = motionService
        self.healthAuthorization = healthAuthorization
        self.goalService = goalService
        self.badgeService = badgeService
        self.dataStore = dataStore
        self.streakCalculator = streakCalculator
        self.userDefaults = userDefaults
        self.calculator = calculator
        self.now = now
        self.sendToWatch = sendToWatch
        self.activitySettings = ActivitySettings.current(userDefaults: userDefaults)
        self.currentGoal = goalService.currentGoal
    }

    func start() async {
        refreshActivitySettings()
        var resolvedHealthAuth: Bool?
        if HealthKitSyncSettings.isEnabled(userDefaults: userDefaults) {
            resolvedHealthAuth = await ensureHealthAuthorizationIfNeeded()
        } else {
            Loggers.sync.info("healthkit.authorization_skipped", metadata: ["reason": "sync_disabled"])
        }

        let startOfDay = calculator.startOfDay(for: now())
        configureLiveUpdates(for: activitySettings.activityMode, startOfDay: startOfDay)

        if let activeTask = refreshChain,
           !activeTask.isCancelled,
           refreshInFlightActivityMode == activitySettings.activityMode {
            await activeTask.value
        } else {
            await refreshTodayData(preauthorizedHealthAvailable: resolvedHealthAuth)
        }
        await refreshStreak()
    }

    func applySettingsChange() async {
        let previousSettings = activitySettings
        refreshActivitySettings()

        if activitySettings.activityMode != previousSettings.activityMode {
            let startOfDay = calculator.startOfDay(for: now())
            weeklyRefreshGeneration += 1
            streakRefreshGeneration += 1
            configureLiveUpdates(for: activitySettings.activityMode, startOfDay: startOfDay)
            if previousSettings.activityMode == .steps, activitySettings.activityMode == .wheelchairPushes {
                emitStepTrackingFormalTrace(action: "SwitchToWheelchair", capturedStartOfDay: startOfDay, refreshInFlight: isRefreshInFlight)
            }
        }

        await refreshTodayData()
        _ = await refreshWeeklySummaries()
        await refreshStreak()
    }

    /// Refresh requested by the Dashboard when it appears or its activity mode changes.
    func refreshForDashboardAppearance() async {
        let desiredMode = ActivitySettings.current(userDefaults: userDefaults).activityMode
        if let activeTask = refreshChain, !activeTask.isCancelled, refreshInFlightActivityMode == desiredMode {
            await activeTask.value
            return
        }
        await refreshTodayData()
    }

    func refreshTodayData() async {
        await refreshTodayData(preauthorizedHealthAvailable: nil)
    }

    private func refreshTodayData(preauthorizedHealthAvailable: Bool?) async {
        // Serialize overlapping refreshes. This method is `async` with many `await`
        // suspension points, and several independent callers (app foreground, background
        // refresh, pull-to-refresh, settings changes) can invoke it concurrently. Without
        // serialization two interleaved runs can overwrite `todaySteps`/`liveBaseline` with an
        // older-but-stale HealthKit read, making the displayed count visibly regress and
        // corrupting the live baseline until the next clean refresh. Chaining each run after
        // the previous one guarantees every invocation's body executes atomically, in order.
        let previous = refreshChain
        refreshInFlightActivityMode = ActivitySettings.current(userDefaults: userDefaults).activityMode
        let task = Task { @MainActor [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            await self?.performRefreshTodayData(preauthorizedHealthAvailable: preauthorizedHealthAvailable)
        }
        refreshChain = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func performRefreshTodayData(preauthorizedHealthAvailable: Bool? = nil) async {
        guard !Task.isCancelled else { return }
        refreshActivitySettings()
        let currentDate = now()
        let startOfDay = calculator.startOfDay(for: currentDate)
        let capturedMode = activitySettings.activityMode
        let hasStalePreviousDayTotals = (
            todaySteps > 0
                || todayDistance > 0
                || todayFloors > 0
                || todayHeartRateSample != nil
        ) && calculator.didCrossMidnight(previousDate: lastUpdated, currentDate: currentDate)
        if hasStalePreviousDayTotals {
            resetTodayForRollover(at: currentDate)
        }
        rollWeeklySummariesIfNeeded(to: currentDate)
        restartLiveUpdatesIfStaleDay(for: capturedMode, startOfDay: startOfDay, currentDate: currentDate)
        isRefreshInFlight = true
        refreshInFlightActivityMode = capturedMode
        defer {
            isRefreshInFlight = false
            refreshInFlightActivityMode = nil
        }
        if formalInitialDayStart == nil {
            formalInitialDayStart = startOfDay
        }
        formalCapturedStartOfDay = startOfDay
        formalCapturedMode = capturedMode
        emitStepTrackingFormalTrace(action: "BeginRefresh", capturedStartOfDay: startOfDay, refreshInFlight: true)
        guard HealthKitSyncSettings.isEnabled(userDefaults: userDefaults) else {
            isUsingMotionFallback = true
            if capturedMode == .steps {
                await refreshTodayDataFromMotion(startOfDay: startOfDay)
            } else {
                clearCurrentActivityData(markStale: true)
            }
            emitStepTrackingFormalTrace(action: "CommitRefresh", capturedStartOfDay: startOfDay, refreshInFlight: false)
            return
        }

        // HealthKit read access cannot be inferred reliably; always attempt queries.
        // If HealthKit is unavailable, fall back to Motion for steps.
        let healthAvailable: Bool
        if let preauthorizedHealthAvailable {
            healthAvailable = preauthorizedHealthAvailable
        } else {
            healthAvailable = await ensureHealthAuthorizationIfNeeded()
        }
        if abortRefreshIfStale(from: startOfDay, mode: capturedMode) { return }
        if !healthAvailable {
            isUsingMotionFallback = true
            if capturedMode == .steps {
                await refreshTodayDataFromMotion(startOfDay: startOfDay)
            } else {
                resetLiveState()
                todaySteps = 0
                todayDistance = 0
                todayFloors = 0
                todayCalories = 0
                // HealthKit is unavailable for every read type, so the latest heart-rate value
                // can no longer be trusted. Clear it explicitly here (the steps path clears it
                // implicitly by failing earlier).
                todayHeartRateSample = nil
                lastUpdated = currentDate
                updateSharedData()
            }
            emitStepTrackingFormalTrace(action: "CommitRefresh", capturedStartOfDay: startOfDay, refreshInFlight: false)
            return
        }

        do {
            switch capturedMode {
            case .steps:
                let hkSteps = try await healthKitService.fetchSteps(from: startOfDay, to: currentDate)
                if abortRefreshIfStale(from: startOfDay, mode: capturedMode) { return }

                // If HealthKit returns 0, attempt Motion as a heuristic: if Motion has steps,
                // HealthKit is likely missing read access and would otherwise show "0".
                if hkSteps == 0 {
                    do {
                        let motionSnapshot = try await motionService.query(from: startOfDay, to: currentDate)
                        if abortRefreshIfStale(from: startOfDay, mode: capturedMode) { return }
                        if motionSnapshot.steps > 0 {
                            Loggers.health.info("healthkit.steps_zero_using_motion", metadata: [
                                "motionSteps": "\(motionSnapshot.steps)"
                            ])
                            isUsingMotionFallback = true
                            // HR is independent of step samples. Always attempt a fresh fetch so we
                            // honor the latest BPM (or fade to "No Data" when there is no recent sample).
                            let sample = await resolveLatestHeartRate(start: startOfDay, end: currentDate)
                            if abortRefreshIfStale(from: startOfDay, mode: capturedMode) { return }
                            let attempt = HeartRateRefreshAttempt(attempted: true, sample: sample)
                            applyMotionSnapshot(
                                motionSnapshot,
                                startOfDay: startOfDay,
                                heartRate: attempt
                            )
                            emitStepTrackingFormalTrace(action: "CommitRefresh", capturedStartOfDay: startOfDay, refreshInFlight: false)
                            return
                        }
                    } catch {
                        guard !Task.isCancelled else { return }
                        if abortRefreshIfStale(from: startOfDay, mode: capturedMode) { return }
                        Loggers.health.info("healthkit.steps_zero_using_motion", metadata: [
                            "motionError": String(describing: error)
                        ])
                        isUsingMotionFallback = true
                        let sample = await resolveLatestHeartRate(start: startOfDay, end: currentDate)
                        if abortRefreshIfStale(from: startOfDay, mode: capturedMode) { return }
                        let attempt = HeartRateRefreshAttempt(attempted: true, sample: sample)
                        clearCurrentActivityData(markStale: true, heartRate: attempt)
                        emitStepTrackingFormalTrace(action: "CommitRefresh", capturedStartOfDay: startOfDay, refreshInFlight: false)
                        return
                    }
                }

                isUsingMotionFallback = false
                async let distanceResult = resolveDistance(steps: hkSteps, start: startOfDay, end: currentDate)
                async let floorsResult = resolveFloors(start: startOfDay, end: currentDate)
                async let heartRateResult = resolveLatestHeartRate(start: startOfDay, end: currentDate)
                let (distance, floors, heartRate) = await (distanceResult, floorsResult, heartRateResult)
                if abortRefreshIfStale(from: startOfDay, mode: capturedMode) { return }
                todaySteps = hkSteps
                todayDistance = distance
                todayFloors = floors
                todayCalories = Double(hkSteps) * AppConstants.Metrics.caloriesPerStep
                todayHeartRateSample = heartRate
                lastUpdated = currentDate
                seedLiveBaseline(
                    startOfDay: startOfDay,
                    healthKitSteps: hkSteps,
                    healthKitDistance: distance,
                    healthKitFloors: floors
                )
                updateSharedData()
                evaluateBadges(steps: hkSteps, streak: nil, distance: distance)
                Loggers.tracking.info("steps.refresh_today", metadata: ["steps": "\(hkSteps)"])
                emitStepTrackingFormalTrace(action: "CommitRefresh", capturedStartOfDay: startOfDay, refreshInFlight: false)

            case .wheelchairPushes:
                isUsingMotionFallback = false
                let pushes = try await healthKitService.fetchWheelchairPushes(from: startOfDay, to: currentDate)
                if abortRefreshIfStale(from: startOfDay, mode: capturedMode) { return }
                async let distanceResult = resolveDistance(steps: pushes, start: startOfDay, end: currentDate)
                async let floorsResult = resolveFloors(start: startOfDay, end: currentDate)
                async let heartRateResult = resolveLatestHeartRate(start: startOfDay, end: currentDate)
                let (distance, floors, heartRate) = await (distanceResult, floorsResult, heartRateResult)
                if abortRefreshIfStale(from: startOfDay, mode: capturedMode) { return }
                todaySteps = pushes
                todayDistance = distance
                todayFloors = floors
                todayCalories = Double(pushes) * AppConstants.Metrics.caloriesPerStep
                todayHeartRateSample = heartRate
                lastUpdated = currentDate
                liveBaseline = nil
                pendingBaseline = nil
                updateSharedData()
                evaluateBadges(steps: pushes, streak: nil, distance: distance)
                Loggers.tracking.info("pushes.refresh_today", metadata: ["pushes": "\(pushes)"])
                emitStepTrackingFormalTrace(action: "CommitRefresh", capturedStartOfDay: startOfDay, refreshInFlight: false)
            }
        } catch {
            guard !Task.isCancelled else { return }
            if abortRefreshIfStale(from: startOfDay, mode: capturedMode) { return }
            Loggers.tracking.error("steps.refresh_failed", metadata: ["error": String(describing: error)])
            if capturedMode == .steps {
                Loggers.motion.info("motion.refresh_fallback", metadata: [
                    "reason": "healthkit_error"
                ])
                isUsingMotionFallback = true
                await refreshTodayDataFromMotion(startOfDay: startOfDay)
            } else {
                clearCurrentActivityData(markStale: true)
            }
            emitStepTrackingFormalTrace(action: "CommitRefresh", capturedStartOfDay: startOfDay, refreshInFlight: false)
        }
    }

    func invalidateStreakRefresh() {
        streakRefreshGeneration += 1
    }

    func refreshStreak() async {
        invalidateStreakRefresh()
        let generation = streakRefreshGeneration
        let capturedStartOfDay = calculator.startOfDay(for: now())
        let capturedMode = ActivitySettings.current(userDefaults: userDefaults).activityMode
        guard HealthKitSyncSettings.isEnabled(userDefaults: userDefaults) else {
            if currentStreak != 0 {
                currentStreak = 0
                updateSharedData()
            }
            return
        }
        do {
            let result = try await streakCalculator.calculateCurrentStreak()
            guard generation == streakRefreshGeneration,
                  !calculator.didCrossMidnight(previousDate: capturedStartOfDay, currentDate: now()),
                  ActivitySettings.current(userDefaults: userDefaults).activityMode == capturedMode,
                  HealthKitSyncSettings.isEnabled(userDefaults: userDefaults) else { return }
            currentStreak = result.count
            updateSharedData()
            evaluateBadges(steps: nil, streak: result.count)
        } catch {
            guard generation == streakRefreshGeneration,
                  !calculator.didCrossMidnight(previousDate: capturedStartOfDay, currentDate: now()),
                  ActivitySettings.current(userDefaults: userDefaults).activityMode == capturedMode,
                  HealthKitSyncSettings.isEnabled(userDefaults: userDefaults) else { return }
            Loggers.tracking.error("streak.refresh_failed", metadata: ["error": String(describing: error)])
        }
    }

    @discardableResult
    func refreshWeeklySummaries() async -> Result<Void, any Error> {
        weeklyRefreshGeneration += 1
        let generation = weeklyRefreshGeneration
        let capturedStartOfDay = calculator.startOfDay(for: now())
        guard HealthKitSyncSettings.isEnabled(userDefaults: userDefaults) else {
            weeklySummaries = []
            updateSharedData()
            Loggers.sync.info("weekly.refresh_skipped", metadata: ["reason": "sync_disabled"])
            return .success(())
        }
        if !LaunchConfiguration.isUITesting() {
            let healthAvailable = await ensureHealthAuthorizationIfNeeded()
            guard generation == weeklyRefreshGeneration,
                  !calculator.didCrossMidnight(previousDate: capturedStartOfDay, currentDate: now()) else {
                return .success(())
            }
            guard healthAvailable else {
                weeklySummaries = []
                updateSharedData()
                Loggers.health.info("weekly.refresh_skipped", metadata: [
                    "reason": "healthkit_unavailable"
                ])
                return .failure(HealthKitError.notAvailable)
            }
        }

        let settings = ActivitySettings.current(userDefaults: userDefaults)

        // Fetch user's actual goal
        let effectiveGoal = goalService.currentGoal

        do {
            let summaries = try await healthKitService.fetchDailySummaries(
                days: 7,
                activityMode: settings.activityMode,
                distanceMode: settings.distanceMode,
                manualStepLength: settings.manualStepLength,
                dailyGoal: effectiveGoal
            )
            guard generation == weeklyRefreshGeneration,
                  !calculator.didCrossMidnight(previousDate: capturedStartOfDay, currentDate: now()),
                  ActivitySettings.current(userDefaults: userDefaults).activityMode == settings.activityMode else {
                return .success(())
            }
            weeklySummaries = summaries.map { summary in
                let resolvedGoal = goalService.goal(forDayContaining: summary.date) ?? effectiveGoal
                let mergedSummary = mergeCurrentDaySummaryIfNeeded(summary, activityMode: settings.activityMode)
                guard resolvedGoal != summary.goal else {
                    return mergedSummary
                }
                return DailyStepSummary(
                    date: mergedSummary.date,
                    steps: mergedSummary.steps,
                    distance: mergedSummary.distance,
                    floors: mergedSummary.floors,
                    calories: mergedSummary.calories,
                    goal: resolvedGoal
                )
            }
            updateSharedData()
            Loggers.tracking.info("weekly.refresh_success", metadata: ["count": "\(summaries.count)"])
            return .success(())
        } catch {
            guard generation == weeklyRefreshGeneration,
                  !calculator.didCrossMidnight(previousDate: capturedStartOfDay, currentDate: now()) else {
                return .success(())
            }
            Loggers.tracking.error("weekly.refresh_failed", metadata: ["error": String(describing: error)])
            return .failure(error)
        }
    }

    @discardableResult
    func updateGoal(_ goal: Int) -> Bool {
        guard goal > 0 else { return false }
        guard goalService.setGoal(goal) else { return false }
        currentGoal = goal
        updateSharedData()
        return true
    }

    @discardableResult
    func updateGoalAndRefresh(_ goal: Int) async -> Bool {
        guard updateGoal(goal) else { return false }
        await refreshStreak()
        _ = await refreshWeeklySummaries()
        return true
    }

    /// Triggers the system prompt for Motion & Fitness permissions (if needed).
    /// This is used from onboarding/settings flows.
    func requestMotionAccessProbe() async {
        refreshActivitySettings()
        let currentDate = now()
        let startOfDay = calculator.startOfDay(for: currentDate)
        rollWeeklySummariesIfNeeded(to: currentDate)
        restartLiveUpdatesIfStaleDay(
            for: activitySettings.activityMode,
            startOfDay: startOfDay,
            currentDate: currentDate
        )
        await refreshTodayDataFromMotion(startOfDay: startOfDay)
    }

    private func ensureHealthAuthorizationIfNeeded() async -> Bool {
        // Unit/UI tests use mock HealthKit services; avoid querying real authorization state,
        // but still exercise the "requestAuthorization" call so tests can verify integration.
        if LaunchConfiguration.isTesting() {
            do {
                try await healthKitService.requestAuthorization()
            } catch {
                Loggers.health.warning("healthkit.authorization_request_failed_in_tests", metadata: [
                    "error": error.localizedDescription
                ])
            }
            return true
        }

        await healthAuthorization.refreshStatus()
        switch healthAuthorization.status {
        case .unavailable:
            return false
        case .requested:
            return true
        case .shouldRequest:
            do {
                try await healthKitService.requestAuthorization()
            } catch {
                Loggers.health.warning("healthkit.authorization_request_failed", metadata: [
                    "error": error.localizedDescription
                ])
            }
            await healthAuthorization.refreshStatus()
            // Even if the user denies, HealthKit will not necessarily throw. Keep attempting queries.
            return healthAuthorization.status != .unavailable
        }
    }

    private func updateLiveData(from snapshot: PedometerSnapshot, generation: Int) {
        guard generation == liveStreamGeneration else { return }
        guard activitySettings.activityMode == .steps else { return }
        let currentDate = now()
        let currentDayStart = calculator.startOfDay(for: currentDate)
        if let activeStreamDayStart = liveStreamDayStart ?? liveSnapshotDayStart,
           calculator.didCrossMidnight(previousDate: activeStreamDayStart, currentDate: currentDate) {
            resetTodayForRollover(at: currentDate)
            configureLiveUpdates(for: .steps, startOfDay: currentDayStart)
            emitStepTrackingFormalTrace(action: "MidnightRollover", capturedStartOfDay: activeStreamDayStart, refreshInFlight: isRefreshInFlight)
            return
        }
        lastLiveSnapshot = snapshot
        seedPendingBaselineIfNeeded(using: snapshot, currentDate: currentDate)
        let baseline = currentBaseline(currentDate: currentDate)
        let steps = snapshot.steps + (baseline?.stepsOffset ?? 0)
        let distance = activitySettings.distanceMode == .manual
            ? Double(steps) * activitySettings.manualStepLength
            : snapshot.distance + (baseline?.distanceOffset ?? 0)
        let floors = snapshot.floorsAscended + (baseline?.floorsOffset ?? 0)
        todaySteps = steps
        todayDistance = distance
        todayFloors = floors
        todayCalories = Double(steps) * AppConstants.Metrics.caloriesPerStep
        lastUpdated = currentDate
        rollWeeklySummariesIfNeeded(to: currentDate)
        updateSharedData()
    }

    private func refreshActivitySettings() {
        activitySettings = ActivitySettings.current(userDefaults: userDefaults)
    }

    private func configureLiveUpdates(for mode: ActivityTrackingMode, startOfDay: Date) {
        liveStreamGeneration &+= 1
        let generation = liveStreamGeneration
        motionService.stopLiveUpdates()
        liveStreamDayStart = nil
        resetLiveState()

        guard mode == .steps else { return }

        liveStreamDayStart = startOfDay
        liveSnapshotDayStart = startOfDay
        do {
            try motionService.startLiveUpdates(from: startOfDay) { [weak self] snapshot in
                guard let self else { return }
                self.updateLiveData(from: snapshot, generation: generation)
            }
        } catch {
            Loggers.motion.warning("motion.start_failed", metadata: ["error": String(describing: error)])
        }
    }

    private func restartLiveUpdatesIfStaleDay(
        for mode: ActivityTrackingMode,
        startOfDay: Date,
        currentDate: Date
    ) {
        guard let activeDayStart = liveStreamDayStart ?? liveSnapshotDayStart,
              calculator.didCrossMidnight(previousDate: activeDayStart, currentDate: currentDate) else {
            return
        }
        configureLiveUpdates(for: mode, startOfDay: startOfDay)
    }

    private func resetLiveState() {
        liveBaseline = nil
        pendingBaseline = nil
        lastLiveSnapshot = nil
        liveSnapshotDayStart = nil
    }

    private func resetTodayForRollover(at date: Date) {
        weeklyRefreshGeneration += 1
        streakRefreshGeneration += 1
        todaySteps = 0
        todayDistance = 0
        todayFloors = 0
        todayCalories = 0
        todayHeartRateSample = nil
        rollWeeklySummariesIfNeeded(to: date)
        lastUpdated = date
        updateSharedData()
    }

    private func rollWeeklySummariesIfNeeded(to currentDate: Date) {
        guard !weeklySummaries.isEmpty else { return }
        guard let latestDate = weeklySummaries.map(\.date).max() else { return }
        let daysElapsed = calculator.calendarDaysBetween(from: latestDate, to: currentDate)
        guard daysElapsed != 0 else { return }
        guard daysElapsed > 0 else {
            weeklySummaries = []
            return
        }

        let targetCount = weeklySummaries.count
        let currentDayStart = calculator.startOfDay(for: currentDate)
        let sorted = weeklySummaries.sorted { $0.date < $1.date }
        let retained = daysElapsed >= targetCount ? [] : Array(sorted.dropFirst(daysElapsed))
        let missingCount = targetCount - retained.count
        var rolled = retained
        rolled.reserveCapacity(targetCount)
        for offset in stride(from: missingCount - 1, through: 0, by: -1) {
            let dayDate = calculator.addingDays(-offset, to: currentDayStart) ?? currentDayStart
            rolled.append(
                DailyStepSummary(
                    date: dayDate,
                    steps: 0,
                    distance: 0,
                    floors: 0,
                    calories: 0,
                    goal: currentGoal
                )
            )
        }
        weeklySummaries = rolled
    }

    private func evaluateBadges(steps: Int?, streak: Int?, distance: Double? = nil) {
        var earnedTypes = badgeService.earnedBadgeTypes()

        if let steps {
            let stepBadges = BadgeDefinitions.all.filter {
                $0.type.category == .steps && steps >= $0.requiredValue
            }
            for badge in stepBadges {
                let unlocked = badgeService.unlock(
                    badge.type,
                    metadata: [
                        "steps": "\(steps)",
                        "required": "\(badge.requiredValue)"
                    ],
                    existingBadgeTypes: earnedTypes
                )
                if unlocked {
                    earnedTypes.insert(badge.type)
                }
            }
        }

        if let streak {
            let streakBadges = BadgeDefinitions.all.filter {
                $0.type.category == .streak && streak >= $0.requiredValue
            }
            for badge in streakBadges {
                let unlocked = badgeService.unlock(
                    badge.type,
                    metadata: [
                        "streak": "\(streak)",
                        "required": "\(badge.requiredValue)"
                    ],
                    existingBadgeTypes: earnedTypes
                )
                if unlocked {
                    earnedTypes.insert(badge.type)
                }
            }
        }

        if let distance {
            // `distance` is the day's walking/running distance in meters, matched against the
            // meter thresholds in BadgeDefinitions. HealthKit sums come from any writer app, and
            // `Int(_: Double)` traps on non-finite values and on finite ones at or beyond 2^63.
            let distanceMeters = HealthCount.clamped(distance)
            let distanceBadges = BadgeDefinitions.all.filter {
                $0.type.category == .distance && distanceMeters >= $0.requiredValue
            }
            for badge in distanceBadges {
                let unlocked = badgeService.unlock(
                    badge.type,
                    metadata: [
                        "distance": "\(distanceMeters)",
                        "required": "\(badge.requiredValue)"
                    ],
                    existingBadgeTypes: earnedTypes
                )
                if unlocked {
                    earnedTypes.insert(badge.type)
                }
            }
        }
    }

    private func resolveDistance(steps: Int, start: Date, end: Date) async -> Double {
        switch activitySettings.distanceMode {
        case .manual:
            return Double(steps) * activitySettings.manualStepLength
        case .automatic:
            do {
                switch activitySettings.activityMode {
                case .steps:
                    return try await healthKitService.fetchDistance(from: start, to: end)
                case .wheelchairPushes:
                    // Surface the real `distanceWheelchair` sample. Previous behavior hardcoded
                    // zero and silently shipped a worse UX to wheelchair users.
                    return try await healthKitService.fetchWheelchairDistance(from: start, to: end)
                }
            } catch {
                Loggers.health.warning("healthkit.distance_unavailable", metadata: [
                    "error": error.localizedDescription,
                    "mode": activitySettings.activityMode.rawValue
                ])
                // Walking mode has a meaningful manual fallback (steps × stride length); wheelchair
                // mode has no analogous multiplier, so we return 0 rather than invent a number.
                return activitySettings.activityMode == .steps
                    ? Double(steps) * activitySettings.manualStepLength
                    : 0
            }
        }
    }

    private func resolveFloors(start: Date, end: Date) async -> Int {
        do {
            return try await healthKitService.fetchFloors(from: start, to: end)
        } catch {
            Loggers.health.warning("healthkit.floors_unavailable", metadata: [
                "error": error.localizedDescription
            ])
            return 0
        }
    }

    private func resolveLatestHeartRate(start: Date, end: Date) async -> HeartRateSample? {
        do {
            return try await healthKitService.fetchLatestHeartRateSample(from: start, to: end)
        } catch {
            Loggers.health.warning("healthkit.heart_rate_unavailable", metadata: [
                "error": error.localizedDescription
            ])
            return nil
        }
    }

    private struct HeartRateRefreshAttempt {
        let attempted: Bool
        let sample: HeartRateSample?
    }

    private func refreshTodayDataFromMotion(startOfDay: Date) async {
        guard !Task.isCancelled else { return }
        guard activitySettings.activityMode == .steps else {
            Loggers.motion.info("motion.refresh_skipped", metadata: ["reason": "unsupported_mode"])
            clearCurrentActivityData(markStale: true)
            return
        }
        // Heart-rate samples are independent of the step path. When sync is enabled we explicitly
        // re-query HealthKit so a transient step-query failure never wipes a real Apple Watch BPM,
        // and so the display naturally fades to "No Data" when there is no recent sample. Sync
        // disabled means we must not query HealthKit, so clear any previously cached BPM.
        let heartRateAttempt: HeartRateRefreshAttempt
        if HealthKitSyncSettings.isEnabled(userDefaults: userDefaults) {
            let sample = await resolveLatestHeartRate(start: startOfDay, end: now())
            if abortMotionRefreshIfStale(from: startOfDay) { return }
            heartRateAttempt = HeartRateRefreshAttempt(attempted: true, sample: sample)
        } else {
            heartRateAttempt = HeartRateRefreshAttempt(attempted: true, sample: nil)
        }
        do {
            let snapshot = try await motionService.query(from: startOfDay, to: now())
            if abortMotionRefreshIfStale(from: startOfDay) { return }
            applyMotionSnapshot(snapshot, startOfDay: startOfDay, heartRate: heartRateAttempt)
        } catch {
            guard !Task.isCancelled else { return }
            if abortMotionRefreshIfStale(from: startOfDay) { return }
            Loggers.motion.warning("motion.refresh_failed", metadata: ["error": String(describing: error)])
            clearCurrentActivityData(markStale: true, heartRate: heartRateAttempt)
        }
    }

    private func applyMotionSnapshot(
        _ snapshot: PedometerSnapshot,
        startOfDay: Date,
        heartRate: HeartRateRefreshAttempt = HeartRateRefreshAttempt(attempted: false, sample: nil)
    ) {
        let distance = resolveMotionDistance(snapshot: snapshot)
        todaySteps = snapshot.steps
        todayDistance = distance
        todayFloors = snapshot.floorsAscended
        todayCalories = Double(snapshot.steps) * AppConstants.Metrics.caloriesPerStep
        // Only mutate HR when we actually queried for it. That keeps a known-good sample on screen
        // through transient step-query failures, while still flipping to "No Data" the moment a
        // refresh attempt comes back empty (the Apple Watch app's behavior).
        // See implementation-notes.html#finding-heart-rate-clobber.
        if heartRate.attempted {
            todayHeartRateSample = heartRate.sample
        }
        lastUpdated = now()
        seedMotionBaseline(snapshot: snapshot, startOfDay: startOfDay)
        updateSharedData()
        evaluateBadges(steps: snapshot.steps, streak: nil, distance: distance)
        Loggers.tracking.info("steps.refresh_today_motion", metadata: ["steps": "\(snapshot.steps)"])
    }

    private func clearCurrentActivityData(
        markStale: Bool,
        heartRate: HeartRateRefreshAttempt = HeartRateRefreshAttempt(attempted: true, sample: nil)
    ) {
        todaySteps = 0
        todayDistance = 0
        todayFloors = 0
        todayCalories = 0
        if heartRate.attempted {
            todayHeartRateSample = heartRate.sample
        }
        lastUpdated = markStale ? .distantPast : now()
        resetLiveState()
        updateSharedData()
    }

    private func resolveMotionDistance(snapshot: PedometerSnapshot) -> Double {
        switch activitySettings.distanceMode {
        case .manual:
            return Double(snapshot.steps) * activitySettings.manualStepLength
        case .automatic:
            if snapshot.distance > 0 {
                return snapshot.distance
            }
            return Double(snapshot.steps) * activitySettings.manualStepLength
        }
    }

    private func seedMotionBaseline(snapshot: PedometerSnapshot, startOfDay: Date) {
        restartLiveUpdatesIfStaleDay(
            for: activitySettings.activityMode,
            startOfDay: startOfDay,
            currentDate: startOfDay
        )
        lastLiveSnapshot = snapshot
        liveSnapshotDayStart = startOfDay
        liveBaseline = LiveStepBaseline(
            dayStart: startOfDay,
            stepsOffset: 0,
            distanceOffset: 0,
            floorsOffset: 0
        )
        pendingBaseline = nil
    }

    private func updateSharedData() {
        let timestamp = now()
        let shared = SharedStepData(
            todaySteps: todaySteps,
            goalSteps: currentGoal,
            goalProgress: Double(todaySteps) / Double(max(currentGoal, 1)),
            currentStreak: currentStreak,
            lastUpdated: lastUpdated,
            weeklySteps: weeklySummaries.map(\.steps),
            activityMode: activitySettings.activityMode
        )
        dataStore.update(shared)
        if shouldSendToWatch(shared, at: timestamp) {
            lastWatchSentData = shared
            lastWatchSentAt = timestamp
            sendToWatch(shared)
        }

        // Widgets should reflect new data, but StepTrackingService can update very frequently.
        // Throttle reloads to avoid spamming WidgetKit (and to reduce battery impact).
        reloadWidgetsIfNeeded(steps: todaySteps)
    }

    private func shouldSendToWatch(_ next: SharedStepData, at timestamp: Date) -> Bool {
        guard let lastWatchSentData, let lastWatchSentAt else { return true }
        let effectiveStaleness: TimeInterval = next.todaySteps == lastWatchSentData.todaySteps ? 45 * 60 : 5
        return SharedStepDataWritePolicy.shouldPersistImmediately(
            previous: lastWatchSentData,
            next: next,
            lastPersistedAt: lastWatchSentAt,
            now: timestamp,
            maximumStaleness: effectiveStaleness,
            milestoneDelta: 10
        )
    }

    func flushSharedData() {
        dataStore.flush()
    }

    private func reloadWidgetsIfNeeded(steps: Int) {
        #if canImport(WidgetKit)
        let now = now()
        let mode = activitySettings.activityMode
        guard Self.shouldReloadWidgets(
            lastReloadAt: lastWidgetReloadAt,
            lastReloadSteps: lastWidgetReloadSteps,
            newSteps: steps,
            lastReloadMode: lastWidgetReloadMode,
            newMode: mode,
            now: now
        ) else {
            return
        }

        // WidgetKit may service the reload immediately, so make the latest payload durable first.
        dataStore.flush()
        lastWidgetReloadAt = now
        lastWidgetReloadSteps = steps
        lastWidgetReloadMode = mode

        WidgetCenter.shared.reloadTimelines(ofKind: WidgetKinds.stepCount)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetKinds.progressRing)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetKinds.weeklyChart)
        Signposts.sync.event("WidgetTimelinesReloaded")
        #endif
    }

    /// Pure decision for the widget-reload throttle. Exposed at module scope so it can be
    /// tested without standing up `WidgetCenter`.
    ///
    /// Rules (in order):
    /// 1. Never reloaded yet → reload.
    /// 2. Day changed since the last push → reload (defeats the post-midnight blackout where
    ///    `0 - yesterdaysTotal < 0` and the delta guard suppresses the reload, leaving the
    ///    home-screen widget stuck on yesterday's count for up to 5 minutes).
    /// 3. Within 5-minute throttle AND step delta &lt; 200 → skip.
    /// 4. Otherwise → reload.
    static func shouldReloadWidgets(
        lastReloadAt: Date?,
        lastReloadSteps: Int?,
        newSteps: Int,
        lastReloadMode: ActivityTrackingMode? = nil,
        newMode: ActivityTrackingMode? = nil,
        now: Date,
        calendar: Calendar = .autoupdatingCurrent,
        minInterval: TimeInterval = 5 * 60,
        minDeltaSteps: Int = 200
    ) -> Bool {
        // Mode switches relabel every widget (steps vs pushes), so they bypass the throttle.
        if let lastReloadMode, let newMode, lastReloadMode != newMode { return true }
        guard let last = lastReloadAt else { return true }

        if !calendar.isDate(last, inSameDayAs: now) {
            return true
        }

        if now.timeIntervalSince(last) < minInterval {
            if let lastSteps = lastReloadSteps, abs(newSteps - lastSteps) < minDeltaSteps {
                return false
            }
        }

        return true
    }

    private func mergeCurrentDaySummaryIfNeeded(
        _ summary: DailyStepSummary,
        activityMode: ActivityTrackingMode
    ) -> DailyStepSummary {
        guard activityMode == .steps else { return summary }
        // Use the service's `calculator` (same calendar instance as every other day-boundary
        // decision here) instead of a one-off `Calendar.current`, so the current-day merge stays
        // consistent with `seedLiveBaseline`/`currentBaseline` and is exercisable under a fixed
        // test calendar.
        let currentDate = now()
        guard !calculator.didCrossMidnight(previousDate: summary.date, currentDate: currentDate) else {
            return summary
        }
        guard !calculator.didCrossMidnight(previousDate: lastUpdated, currentDate: currentDate) else {
            return summary
        }

        let mergedSteps = max(summary.steps, todaySteps)
        guard mergedSteps != summary.steps else { return summary }

        let mergedDistance = max(summary.distance, todayDistance)
        let mergedFloors = max(summary.floors, todayFloors)
        return DailyStepSummary(
            date: summary.date,
            steps: mergedSteps,
            distance: mergedDistance,
            floors: mergedFloors,
            calories: Double(mergedSteps) * AppConstants.Metrics.caloriesPerStep,
            goal: summary.goal
        )
    }

    private func currentBaseline(currentDate: Date) -> LiveStepBaseline? {
        guard let baseline = liveBaseline else { return nil }
        guard !calculator.didCrossMidnight(previousDate: baseline.dayStart, currentDate: currentDate) else {
            liveBaseline = nil
            return nil
        }
        return baseline
    }

    private func seedLiveBaseline(
        startOfDay: Date,
        healthKitSteps: Int,
        healthKitDistance: Double,
        healthKitFloors: Int
    ) {
        // Keep live updates at max(HealthKit, CMPedometer) to avoid double-counting Apple Watch steps.
        guard activitySettings.activityMode == .steps else {
            liveBaseline = nil
            pendingBaseline = nil
            return
        }
        if let snapshot = lastLiveSnapshot,
           let snapshotDayStart = liveSnapshotDayStart,
           !calculator.didCrossMidnight(previousDate: snapshotDayStart, currentDate: startOfDay) {
            liveBaseline = LiveStepBaseline(
                dayStart: startOfDay,
                stepsOffset: max(healthKitSteps - snapshot.steps, 0),
                distanceOffset: max(healthKitDistance - snapshot.distance, 0),
                floorsOffset: max(healthKitFloors - snapshot.floorsAscended, 0)
            )
            pendingBaseline = nil
        } else {
            pendingBaseline = LiveBaselineSeed(
                dayStart: startOfDay,
                steps: healthKitSteps,
                distance: healthKitDistance,
                floors: healthKitFloors
            )
            liveBaseline = nil
        }
    }

    private func seedPendingBaselineIfNeeded(using snapshot: PedometerSnapshot, currentDate: Date) {
        guard let pendingBaseline else { return }
        guard !calculator.didCrossMidnight(previousDate: pendingBaseline.dayStart, currentDate: currentDate) else {
            self.pendingBaseline = nil
            return
        }
        liveBaseline = LiveStepBaseline(
            dayStart: pendingBaseline.dayStart,
            stepsOffset: max(pendingBaseline.steps - snapshot.steps, 0),
            distanceOffset: max(pendingBaseline.distance - snapshot.distance, 0),
            floorsOffset: max(pendingBaseline.floors - snapshot.floorsAscended, 0)
        )
        self.pendingBaseline = nil
    }

    private func abortMotionRefreshIfStale(from capturedStartOfDay: Date) -> Bool {
        guard !Task.isCancelled else { return true }
        let currentNow = now()
        if calculator.didCrossMidnight(previousDate: capturedStartOfDay, currentDate: currentNow) {
            let newDayStart = calculator.startOfDay(for: currentNow)
            let needsLiveReset = calculator.didCrossMidnight(previousDate: lastUpdated, currentDate: currentNow)
                || (liveStreamDayStart ?? liveSnapshotDayStart).map { calculator.didCrossMidnight(previousDate: $0, currentDate: currentNow) } == true
            if needsLiveReset {
                configureLiveUpdates(for: activitySettings.activityMode, startOfDay: newDayStart)
            }
            if calculator.didCrossMidnight(previousDate: lastUpdated, currentDate: currentNow) {
                resetTodayForRollover(at: currentNow)
            }
            return true
        }
        return activitySettings.activityMode != .steps
    }

    private func abortRefreshIfStale(from capturedStartOfDay: Date, mode capturedMode: ActivityTrackingMode) -> Bool {
        guard !Task.isCancelled else { return true }
        let currentNow = now()
        if calculator.didCrossMidnight(previousDate: capturedStartOfDay, currentDate: currentNow) {
            let newDayStart = calculator.startOfDay(for: currentNow)
            let needsLiveReset = calculator.didCrossMidnight(previousDate: lastUpdated, currentDate: currentNow)
                || (liveStreamDayStart ?? liveSnapshotDayStart).map { calculator.didCrossMidnight(previousDate: $0, currentDate: currentNow) } == true
            if needsLiveReset {
                configureLiveUpdates(for: activitySettings.activityMode, startOfDay: newDayStart)
            }
            if calculator.didCrossMidnight(previousDate: lastUpdated, currentDate: currentNow) {
                resetTodayForRollover(at: currentNow)
            }
            Loggers.tracking.info("steps.refresh_aborted_midnight_rollover")
            isRefreshInFlight = false
            emitStepTrackingFormalTrace(action: "CommitRefresh", capturedStartOfDay: capturedStartOfDay, refreshInFlight: false)
            return true
        }
        guard activitySettings.activityMode == capturedMode else {
            Loggers.tracking.info("steps.refresh_aborted_mode_changed")
            isRefreshInFlight = false
            emitStepTrackingFormalTrace(action: "CommitRefresh", capturedStartOfDay: capturedStartOfDay, refreshInFlight: false)
            return true
        }
        return false
    }

    func emitStepTrackingFormalTrace(
        action: String?,
        capturedStartOfDay: Date,
        refreshInFlight: Bool
    ) {
        guard let formalTraceObserver else { return }
        let anchorDay = formalInitialDayStart ?? capturedStartOfDay
        let effectiveCaptured = formalCapturedStartOfDay ?? capturedStartOfDay
        let effectiveCapturedMode = formalCapturedMode ?? activitySettings.activityMode
        let currentNow = now()
        let currentDayIndex = calculator.didCrossMidnight(previousDate: anchorDay, currentDate: currentNow) ? 2 : 1
        let capturedDayIndex = calculator.didCrossMidnight(previousDate: anchorDay, currentDate: effectiveCaptured) ? 2 : 1
        let displayedDayIndex = calculator.didCrossMidnight(previousDate: anchorDay, currentDate: lastUpdated) ? 2 : 1
        formalTraceObserver(FormalTraceObservation(
            action: action,
            state: [
                "day": .int(currentDayIndex),
                "displayedDay": .int(displayedDayIndex),
                "refreshInFlight": .bool(refreshInFlight),
                "capturedDay": .int(capturedDayIndex),
                "capturedMode": .string(effectiveCapturedMode == .steps ? "steps" : "wheelchair"),
                "concurrentFetches": .int(refreshInFlight ? 1 : 0),
                "mode": .string(activitySettings.activityMode == .steps ? "steps" : "wheelchair"),
                "hasLiveBaseline": .bool(liveBaseline != nil || pendingBaseline != nil)
            ]
        ))
    }
}

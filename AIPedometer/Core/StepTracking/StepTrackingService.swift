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
    private struct RefreshContext {
        let startOfDay: Date
        let requestedAt: Date
        let mode: ActivityTrackingMode
        let syncEnabled: Bool
        let generation: Int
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
    @ObservationIgnored private var livePedometer: LivePedometer = .stopped(nil)
    @ObservationIgnored private var lastWidgetReload: (at: Date, steps: Int, mode: ActivityTrackingMode)?
    @ObservationIgnored private var refreshChain: Task<Void, Never>?
    @ObservationIgnored private var liveStreamGeneration = 0
    @ObservationIgnored private var settingsGeneration = 0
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
        activitySettings = ActivitySettings.current(userDefaults: userDefaults)
        var resolvedHealthAuth: Bool?
        if HealthKitSyncSettings.isEnabled(userDefaults: userDefaults) {
            resolvedHealthAuth = await ensureHealthAuthorizationIfNeeded()
        } else {
            Loggers.sync.info("healthkit.authorization_skipped", metadata: ["reason": "sync_disabled"])
        }

        configureLiveUpdates(startOfDay: calculator.startOfDay(for: now()))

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
        adoptActivitySettings()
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
        // Serialize overlapping refreshes. A refresh is `async` with many `await`
        // suspension points, and several independent callers (app foreground, background
        // refresh, pull-to-refresh, settings changes) can invoke it concurrently. Without
        // serialization two interleaved runs can overwrite `todaySteps` and the live baseline
        // with an older-but-stale HealthKit read, making the displayed count visibly regress
        // until the next clean refresh. Chaining each run after the previous one guarantees
        // every invocation's body executes atomically, in order.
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

    private func performRefreshTodayData(preauthorizedHealthAvailable: Bool?) async {
        guard !Task.isCancelled else { return }
        adoptActivitySettings()
        let currentDate = now()
        let hasTotals = todaySteps > 0 || todayDistance > 0 || todayFloors > 0 || todayHeartRateSample != nil
        if hasTotals, calculator.didCrossMidnight(previousDate: lastUpdated, currentDate: currentDate) {
            resetTodayForRollover(at: currentDate)
        }
        let context = beginDayRead(at: currentDate)
        isRefreshInFlight = true
        refreshInFlightActivityMode = context.mode
        defer {
            isRefreshInFlight = false
            refreshInFlightActivityMode = nil
            emitStepTrackingFormalTrace(action: "CommitRefresh", capturedStartOfDay: context.startOfDay, refreshInFlight: false)
        }
        if formalInitialDayStart == nil {
            formalInitialDayStart = context.startOfDay
        }
        formalCapturedStartOfDay = context.startOfDay
        formalCapturedMode = context.mode
        emitStepTrackingFormalTrace(action: "BeginRefresh", capturedStartOfDay: context.startOfDay, refreshInFlight: true)

        guard let activity = await readTodayActivity(context, preauthorizedHealthAvailable: preauthorizedHealthAvailable) else {
            return
        }
        commit(activity, context)
    }

    /// Keep the serialization chain, but don't let Dashboard join a retired request.
    func invalidatePendingRefreshes() {
        settingsGeneration += 1
        refreshInFlightActivityMode = nil
        weeklyRefreshGeneration += 1
        streakRefreshGeneration += 1
    }

    func refreshStreak() async {
        streakRefreshGeneration += 1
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
        func isCurrent() -> Bool {
            generation == streakRefreshGeneration
                && !calculator.didCrossMidnight(previousDate: capturedStartOfDay, currentDate: now())
                && ActivitySettings.current(userDefaults: userDefaults).activityMode == capturedMode
                && HealthKitSyncSettings.isEnabled(userDefaults: userDefaults)
        }
        do {
            let result = try await streakCalculator.calculateCurrentStreak()
            guard isCurrent() else { return }
            currentStreak = result.count
            updateSharedData()
            evaluateBadges(steps: nil, streak: result.count)
        } catch {
            guard isCurrent() else { return }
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
        func isCurrent() -> Bool {
            generation == weeklyRefreshGeneration
                && !calculator.didCrossMidnight(previousDate: capturedStartOfDay, currentDate: now())
                && HealthKitSyncSettings.isEnabled(userDefaults: userDefaults)
        }
        if !LaunchConfiguration.isUITesting {
            let healthAvailable = await ensureHealthAuthorizationIfNeeded()
            guard isCurrent() else {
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
            guard isCurrent(),
                  ActivitySettings.current(userDefaults: userDefaults).activityMode == settings.activityMode else {
                return .success(())
            }
            weeklySummaries = summaries.map { summary in
                let merged = mergeCurrentDaySummaryIfNeeded(summary, activityMode: settings.activityMode)
                return goalService.applyingHistoricalGoal(to: merged, fallback: effectiveGoal)
            }
            updateSharedData()
            Loggers.tracking.info("weekly.refresh_success", metadata: ["count": "\(summaries.count)"])
            return .success(())
        } catch {
            guard isCurrent() else {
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
        adoptActivitySettings()
        let context = beginDayRead(at: now())
        guard var activity = await readFromMotion(context) else { return }
        // A permission probe does not change which source the dashboard says it is using.
        activity.usesMotionFallback = isUsingMotionFallback
        commit(activity, context)
    }

    func flushSharedData() {
        dataStore.flush()
    }

    // MARK: - Read

    /// Reads today's figures. `nil` means the request was retired while it waited: publish nothing.
    private func readTodayActivity(
        _ context: RefreshContext,
        preauthorizedHealthAvailable: Bool?
    ) async -> TodayActivity? {
        guard context.syncEnabled else {
            if context.mode == .steps { return await readFromMotion(context) }
            return TodayActivity(source: .unavailable, lastUpdated: .distantPast, usesMotionFallback: true)
        }

        // HealthKit read access cannot be inferred reliably; always attempt queries.
        // If HealthKit is unavailable, fall back to Motion for steps.
        let healthAvailable: Bool
        if let preauthorizedHealthAvailable {
            healthAvailable = preauthorizedHealthAvailable
        } else {
            healthAvailable = await ensureHealthAuthorizationIfNeeded()
        }
        if abortRefreshIfStale(context) { return nil }
        guard healthAvailable else {
            if context.mode == .steps { return await readFromMotion(context) }
            // HealthKit is unavailable for every read type, so no cached heart rate can be trusted either.
            return TodayActivity(source: .unavailable, lastUpdated: context.requestedAt, usesMotionFallback: true)
        }

        do {
            return try await readFromHealthKit(context)
        } catch {
            if abortRefreshIfStale(context) { return nil }
            Loggers.tracking.error("steps.refresh_failed", metadata: ["error": String(describing: error)])
            guard context.mode == .steps else {
                return TodayActivity(source: .unavailable, lastUpdated: .distantPast, usesMotionFallback: false)
            }
            Loggers.motion.info("motion.refresh_fallback", metadata: ["reason": "healthkit_error"])
            return await readFromMotion(context)
        }
    }

    private func readFromHealthKit(_ context: RefreshContext) async throws -> TodayActivity? {
        let start = context.startOfDay
        let end = context.requestedAt
        let count = context.mode == .steps
            ? try await healthKitService.fetchSteps(from: start, to: end)
            : try await healthKitService.fetchWheelchairPushes(from: start, to: end)
        if abortRefreshIfStale(context) { return nil }

        // If HealthKit returns 0 steps it is likely missing read access and would otherwise show "0",
        // so ask Motion whether it has any.
        if context.mode == .steps, count == 0 {
            do {
                let snapshot = try await motionService.query(from: start, to: end)
                if abortRefreshIfStale(context) { return nil }
                if snapshot.steps > 0 {
                    Loggers.health.info("healthkit.steps_zero_using_motion", metadata: [
                        "motionSteps": "\(snapshot.steps)"
                    ])
                    // HR is independent of step samples. Always attempt a fresh fetch so we honor the
                    // latest BPM (or fade to "No Data" when there is no recent sample).
                    let heartRate = await resolveLatestHeartRate(start: start, end: end)
                    if abortRefreshIfStale(context) { return nil }
                    return motionActivity(snapshot, heartRate: heartRate)
                }
            } catch {
                if abortRefreshIfStale(context) { return nil }
                Loggers.health.info("healthkit.steps_zero_using_motion", metadata: [
                    "motionError": String(describing: error)
                ])
                let heartRate = await resolveLatestHeartRate(start: start, end: end)
                if abortRefreshIfStale(context) { return nil }
                return TodayActivity(
                    source: .unavailable, heartRate: heartRate, lastUpdated: .distantPast, usesMotionFallback: true
                )
            }
        }

        async let distance = resolveDistance(steps: count, start: start, end: end)
        async let floors = resolveFloors(start: start, end: end)
        async let heartRate = resolveLatestHeartRate(start: start, end: end)
        let (resolvedDistance, resolvedFloors, sample) = await (distance, floors, heartRate)
        if abortRefreshIfStale(context) { return nil }
        return TodayActivity(
            source: .healthKit,
            steps: count,
            distance: resolvedDistance,
            floors: resolvedFloors,
            heartRate: sample,
            lastUpdated: end,
            usesMotionFallback: false
        )
    }

    private func readFromMotion(_ context: RefreshContext) async -> TodayActivity? {
        guard !Task.isCancelled else { return nil }
        guard activitySettings.activityMode == .steps else {
            Loggers.motion.info("motion.refresh_skipped", metadata: ["reason": "unsupported_mode"])
            return TodayActivity(source: .unavailable, lastUpdated: .distantPast, usesMotionFallback: true)
        }
        // Heart-rate samples are independent of the step path. With sync on we query HealthKit so a
        // transient step-query failure never wipes a real Apple Watch BPM, and the display fades to
        // "No Data" when there is no recent sample. With sync off we must not query it at all.
        var heartRate: HeartRateSample?
        if context.syncEnabled {
            heartRate = await resolveLatestHeartRate(start: context.startOfDay, end: now())
            if abortRefreshIfStale(context) { return nil }
        }
        do {
            let snapshot = try await motionService.query(from: context.startOfDay, to: now())
            if abortRefreshIfStale(context) { return nil }
            return motionActivity(snapshot, heartRate: heartRate)
        } catch {
            if abortRefreshIfStale(context) { return nil }
            Loggers.motion.warning("motion.refresh_failed", metadata: ["error": String(describing: error)])
            return TodayActivity(
                source: .unavailable, heartRate: heartRate, lastUpdated: .distantPast, usesMotionFallback: true
            )
        }
    }

    // MARK: - Resolve

    private func motionActivity(_ snapshot: PedometerSnapshot, heartRate: HeartRateSample?) -> TodayActivity {
        let usesPedometerDistance = activitySettings.distanceMode == .automatic && snapshot.distance > 0
        return TodayActivity(
            source: .motion(snapshot),
            steps: snapshot.steps,
            distance: usesPedometerDistance
                ? snapshot.distance
                : Double(snapshot.steps) * activitySettings.manualStepLength,
            floors: snapshot.floorsAscended,
            heartRate: heartRate,
            lastUpdated: now(),
            usesMotionFallback: true
        )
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

    // MARK: - Commit

    private func commit(_ activity: TodayActivity, _ context: RefreshContext) {
        isUsingMotionFallback = activity.usesMotionFallback
        todaySteps = activity.steps
        todayDistance = activity.distance
        todayFloors = activity.floors
        todayCalories = Double(activity.steps) * AppConstants.Metrics.caloriesPerStep
        todayHeartRateSample = activity.heartRate
        lastUpdated = activity.lastUpdated

        switch activity.source {
        case .healthKit where context.mode == .steps:
            livePedometer.seed(
                LiveStepTotals(steps: activity.steps, distance: activity.distance, floors: activity.floors)
            )
        case .motion(let snapshot):
            livePedometer.adopt(snapshot)
        case .healthKit, .unavailable:
            livePedometer.dropBaseline()
        }
        updateSharedData()

        if case .unavailable = activity.source { return }
        evaluateBadges(steps: activity.steps, streak: nil, distance: activity.distance)
        if case .motion = activity.source {
            Loggers.tracking.info("steps.refresh_today_motion", metadata: ["steps": "\(activity.steps)"])
        } else if context.mode == .steps {
            Loggers.tracking.info("steps.refresh_today", metadata: ["steps": "\(activity.steps)"])
        } else {
            Loggers.tracking.info("pushes.refresh_today", metadata: ["pushes": "\(activity.steps)"])
        }
    }

    // MARK: - Settings and day

    /// The one place that takes on changed settings mid-session. The stream is reconciled against the mode
    /// it was configured for, so a refresh that reads a new mode first cannot hide the change.
    private func adoptActivitySettings() {
        let previousMode = livePedometer.mode ?? activitySettings.activityMode
        activitySettings = ActivitySettings.current(userDefaults: userDefaults)
        if activitySettings.activityMode != previousMode {
            let startOfDay = calculator.startOfDay(for: now())
            invalidatePendingRefreshes()
            // Steps are not pushes: showing the old week with the new unit would be wrong.
            weeklySummaries = []
            configureLiveUpdates(startOfDay: startOfDay)
            if activitySettings.activityMode == .wheelchairPushes {
                emitStepTrackingFormalTrace(action: "SwitchToWheelchair", capturedStartOfDay: startOfDay, refreshInFlight: isRefreshInFlight)
            }
        } else if case .stopped(.steps?) = livePedometer {
            // The last start failed; try again.
            configureLiveUpdates(startOfDay: calculator.startOfDay(for: now()))
        }
    }

    /// Brings the weekly window and the live stream to `date`'s day and captures what the read depends on.
    private func beginDayRead(at date: Date) -> RefreshContext {
        let startOfDay = calculator.startOfDay(for: date)
        rollWeeklySummariesIfNeeded(to: date)
        restartLiveUpdatesIfStaleDay(startOfDay: startOfDay, currentDate: date)
        return RefreshContext(
            startOfDay: startOfDay,
            requestedAt: date,
            mode: activitySettings.activityMode,
            syncEnabled: HealthKitSyncSettings.isEnabled(userDefaults: userDefaults),
            generation: settingsGeneration
        )
    }

    /// Whether the request behind `context` was retired while it waited. A day that changed under it also
    /// rolls today's figures and the live stream over.
    private func abortRefreshIfStale(_ context: RefreshContext) -> Bool {
        guard !Task.isCancelled else { return true }
        let currentNow = now()
        if calculator.didCrossMidnight(previousDate: context.startOfDay, currentDate: currentNow) {
            let displaysOldDay = calculator.didCrossMidnight(previousDate: lastUpdated, currentDate: currentNow)
            let streamsOldDay = livePedometer.day.map {
                calculator.didCrossMidnight(previousDate: $0, currentDate: currentNow)
            } ?? false
            if displaysOldDay || streamsOldDay {
                configureLiveUpdates(startOfDay: calculator.startOfDay(for: currentNow))
            }
            if displaysOldDay {
                resetTodayForRollover(at: currentNow)
            }
            return true
        }
        return context.generation != settingsGeneration
            || context.mode != activitySettings.activityMode
            || context.syncEnabled != HealthKitSyncSettings.isEnabled(userDefaults: userDefaults)
    }

    private func resetTodayForRollover(at date: Date) {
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
        if let rolled = weeklySummaries.rolled(to: currentDate, goal: currentGoal, calculator: calculator) {
            weeklySummaries = rolled
        }
    }

    private func mergeCurrentDaySummaryIfNeeded(
        _ summary: DailyStepSummary,
        activityMode: ActivityTrackingMode
    ) -> DailyStepSummary {
        guard activityMode == .steps else { return summary }
        // Use the service's `calculator` (same calendar instance as every other day-boundary
        // decision here) instead of a one-off `Calendar.current`, so the current-day merge stays
        // consistent with the live stream and is exercisable under a fixed test calendar.
        let currentDate = now()
        guard !calculator.didCrossMidnight(previousDate: summary.date, currentDate: currentDate) else {
            return summary
        }
        guard !calculator.didCrossMidnight(previousDate: lastUpdated, currentDate: currentDate) else {
            return summary
        }

        let mergedSteps = max(summary.steps, todaySteps)
        guard mergedSteps != summary.steps else { return summary }

        return DailyStepSummary(
            date: summary.date,
            steps: mergedSteps,
            distance: max(summary.distance, todayDistance),
            floors: max(summary.floors, todayFloors),
            calories: Double(mergedSteps) * AppConstants.Metrics.caloriesPerStep,
            goal: summary.goal
        )
    }

    // MARK: - Live pedometer

    private func configureLiveUpdates(startOfDay: Date) {
        liveStreamGeneration &+= 1
        let generation = liveStreamGeneration
        motionService.stopLiveUpdates()
        let mode = activitySettings.activityMode
        guard mode == .steps else {
            livePedometer = .stopped(mode)
            return
        }

        livePedometer = .starting(day: startOfDay, seed: nil)
        do {
            try motionService.startLiveUpdates(from: startOfDay) { [weak self] snapshot in
                guard let self else { return }
                self.updateLiveData(from: snapshot, generation: generation)
            }
        } catch {
            livePedometer = .stopped(.steps)
            Loggers.motion.warning("motion.start_failed", metadata: ["error": String(describing: error)])
        }
    }

    private func restartLiveUpdatesIfStaleDay(startOfDay: Date, currentDate: Date) {
        guard let day = livePedometer.day,
              calculator.didCrossMidnight(previousDate: day, currentDate: currentDate) else {
            return
        }
        configureLiveUpdates(startOfDay: startOfDay)
    }

    private func updateLiveData(from snapshot: PedometerSnapshot, generation: Int) {
        guard generation == liveStreamGeneration else { return }
        guard activitySettings.activityMode == .steps else { return }
        let currentDate = now()
        if let streamDay = livePedometer.day,
           calculator.didCrossMidnight(previousDate: streamDay, currentDate: currentDate) {
            resetTodayForRollover(at: currentDate)
            configureLiveUpdates(startOfDay: calculator.startOfDay(for: currentDate))
            emitStepTrackingFormalTrace(action: "MidnightRollover", capturedStartOfDay: streamDay, refreshInFlight: isRefreshInFlight)
            return
        }
        let totals = livePedometer.receive(snapshot)
        todaySteps = totals.steps
        todayDistance = activitySettings.distanceMode == .manual
            ? Double(totals.steps) * activitySettings.manualStepLength
            : totals.distance
        todayFloors = totals.floors
        todayCalories = Double(totals.steps) * AppConstants.Metrics.caloriesPerStep
        lastUpdated = currentDate
        rollWeeklySummariesIfNeeded(to: currentDate)
        updateSharedData()
    }

    // MARK: - Publish

    private func ensureHealthAuthorizationIfNeeded() async -> Bool {
        // Unit/UI tests use mock HealthKit services; avoid querying real authorization state,
        // but still exercise the "requestAuthorization" call so tests can verify integration.
        if LaunchConfiguration.isTesting {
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

    private func updateSharedData() {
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
        // Every snapshot is offered: only the watch service knows whether one was delivered, so it throttles.
        sendToWatch(shared)

        // Widgets should reflect new data, but StepTrackingService can update very frequently.
        // Throttle reloads to avoid spamming WidgetKit (and to reduce battery impact).
        reloadWidgetsIfNeeded(steps: todaySteps)
    }

    private func reloadWidgetsIfNeeded(steps: Int) {
        #if canImport(WidgetKit)
        let now = now()
        let mode = activitySettings.activityMode
        guard Self.shouldReloadWidgets(
            lastReloadAt: lastWidgetReload?.at,
            lastReloadSteps: lastWidgetReload?.steps,
            newSteps: steps,
            lastReloadMode: lastWidgetReload?.mode,
            newMode: mode,
            now: now
        ) else {
            return
        }

        // WidgetKit may service the reload immediately, so make the latest payload durable first.
        dataStore.flush()
        lastWidgetReload = (now, steps, mode)

        WidgetCenter.shared.reloadTimelines(ofKind: WidgetKinds.stepCount)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetKinds.progressRing)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetKinds.weeklyChart)
        Signposts.sync.event("WidgetTimelinesReloaded")
        #endif
    }

    private func evaluateBadges(steps: Int?, streak: Int?, distance: Double? = nil) {
        // Distance is the day's meters, matched against the meter thresholds. HealthKit sums come from any
        // writer app, and `Int(_: Double)` traps on non-finite and huge values, hence the clamp.
        let reached: [(category: BadgeCategory, key: String, value: Int?)] = [
            (.steps, "steps", steps),
            (.streak, "streak", streak),
            (.distance, "distance", distance.map { HealthCount.clamped($0) }),
        ]
        for (category, key, value) in reached {
            guard let value else { continue }
            for badge in BadgeDefinitions.all where badge.type.category == category && value >= badge.requiredValue {
                badgeService.unlock(badge.type, metadata: [key: "\(value)", "required": "\(badge.requiredValue)"])
            }
        }
    }

    // MARK: - Formal trace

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
                "hasLiveBaseline": .bool(livePedometer.hasBaseline)
            ]
        ))
    }
}

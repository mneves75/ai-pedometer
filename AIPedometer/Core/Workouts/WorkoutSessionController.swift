import Foundation
import Observation
import SwiftData

enum WorkoutSessionError: Error, Equatable, Sendable, Identifiable {
    case unableToStart(String)
    case metricsUnavailable
    case saveFailed(String)
    case discardFailed(String)
    case sessionUnavailable

    var id: String {
        switch self {
        case .unableToStart(let message):
            "unableToStart-\(message)"
        case .metricsUnavailable:
            "metricsUnavailable"
        case .saveFailed(let message):
            "saveFailed-\(message)"
        case .discardFailed(let message):
            "discardFailed-\(message)"
        case .sessionUnavailable:
            "sessionUnavailable"
        }
    }
}

extension WorkoutSessionError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .unableToStart:
            L10n.localized("Unable to start workout", comment: "Workout error title")
        case .metricsUnavailable:
            L10n.localized("Workout metrics unavailable", comment: "Workout error when live metrics cannot be read")
        case .saveFailed:
            L10n.localized("Unable to save workout", comment: "Workout error when saving fails")
        case .discardFailed:
            L10n.localized("Unable to discard workout", comment: "Workout error when discarding fails")
        case .sessionUnavailable:
            L10n.localized("Workout session unavailable", comment: "Workout error when no active session is found")
        }
    }
}

@Observable
@MainActor
final class WorkoutSessionController {
    /// What the live session carries across its pause segments.
    private struct RunProgress {
        var pauseStartedAt: Date?
        var totalPausedDuration: TimeInterval = 0
        var lastPersistedAt: Date?
        var accumulatedSteps = 0
        var accumulatedDistance: Double = 0
    }

    private let modelContext: ModelContext
    private let healthKitService: any HealthKitServiceProtocol
    private let metricsSource: any WorkoutLiveMetricsSource
    private let liveActivityManager: any LiveActivityManaging
    private let fetchRecoverableSession: @MainActor (ModelContext, FetchDescriptor<WorkoutSession>) throws -> WorkoutSession?
    private let saveModelContext: @MainActor (ModelContext) throws -> Void
    private let now: () -> Date
    private let isExpeditionModeEnabled: () -> Bool
    private var stateMachine = WorkoutStateMachine()

    private var updateTask: Task<Void, Never>?
    private var activeSession: WorkoutSession?
    private var run = RunProgress()
    private var lastLiveActivityUpdate: (at: Date, steps: Int)?
    private var liveActivityThrottleGeneration: UInt64 = 0
    private var inFlightThrottleGeneration: UInt64 = 0
    private var isStartingSession = false
    private(set) var isTerminatingSession = false
    private var orphanCleanupCompleted = false
    @ObservationIgnored private var orphanedActivityCleanup: Task<Void, Never>?
    @ObservationIgnored var formalTraceObserver: (@MainActor @Sendable (FormalTraceObservation) -> Void)?
    private var recoveryLookupSucceeded = false

    private(set) var metrics: WorkoutMetrics?
    var lastError: WorkoutSessionError?
    private(set) var workoutType: WorkoutType?
    private(set) var recoverableSession: WorkoutSession?
    private(set) var isExpeditionModeActive = false
    var isPresenting = false

    private static let liveActivityUpdateInterval: TimeInterval = 20
    private static let liveActivityStepDelta = 25

    init(
        modelContext: ModelContext,
        healthKitService: any HealthKitServiceProtocol,
        metricsSource: any WorkoutLiveMetricsSource,
        liveActivityManager: any LiveActivityManaging = NoopLiveActivityManager(),
        fetchRecoverableSession: @escaping @MainActor (ModelContext, FetchDescriptor<WorkoutSession>) throws -> WorkoutSession? = {
            try $0.fetch($1).first
        },
        saveModelContext: @escaping @MainActor (ModelContext) throws -> Void = { try $0.save() },
        now: @escaping () -> Date = { .now },
        isExpeditionModeEnabled: @escaping () -> Bool = {
            UserDefaults.standard.bool(forKey: AppConstants.UserDefaultsKeys.expeditionModeEnabled)
        }
    ) {
        self.modelContext = modelContext
        self.healthKitService = healthKitService
        self.metricsSource = metricsSource
        self.liveActivityManager = liveActivityManager
        self.fetchRecoverableSession = fetchRecoverableSession
        self.saveModelContext = saveModelContext
        self.now = now
        self.isExpeditionModeEnabled = isExpeditionModeEnabled
        loadRecoverableSession()
        // Nothing can be live in-process at init, so any activity still running belongs to a previous
        // launch and is showing frozen metrics. Clear it here rather than waiting for the user to act on
        // the recovered session, which they may never do. `startWorkout` awaits this task before requesting
        // a new activity, so a late-running cleanup can never end the activity this process just started.
        orphanedActivityCleanup = Task { [weak self, liveActivityManager] in
            await liveActivityManager.endOrphanedActivities()
            self?.orphanCleanupCompleted = true
            self?.emitFormalTrace(action: "FinishCleanup")
        }
    }

    var state: WorkoutState {
        stateMachine.state
    }

    var isActive: Bool {
        switch state {
        case .active, .paused, .preparing:
            return true
        default:
            return false
        }
    }

    var elapsedTime: TimeInterval {
        guard let metrics else { return 0 }
        let end = run.pauseStartedAt ?? now()
        let total = end.timeIntervalSince(metrics.startTime) - run.totalPausedDuration
        return max(total, 0)
    }

    var metricsRefreshIntervalSeconds: Int {
        isExpeditionModeActive ? 60 : 5
    }

    var requiresWorkoutRecovery: Bool {
        recoverableSession != nil
    }

    func startWorkout(type: WorkoutType, targetSteps: Int?) async {
        guard !isStartingSession, activeSession == nil else {
            if activeSession != nil {
                isPresenting = true
            }
            return
        }
        let awaitedCleanup = await awaitOrphanedActivityCleanup()
        guard let session = beginSession(type: type, targetSteps: targetSteps) else { return }
        emitFormalTrace(action: awaitedCleanup ? "StartWorkoutResume" : "StartWorkoutEnter")
        isPresenting = true
        await prepare(session)
    }

    func pauseWorkout() {
        guard !isTerminatingSession else { return }
        guard case .active = state else { return }
        captureLatestMetrics()
        run.pauseStartedAt = now()
        if let metrics {
            run.accumulatedSteps = metrics.steps
            run.accumulatedDistance = metrics.distance
        }
        metricsSource.stop()
        updateTask?.cancel()
        stateMachine.send(.pause)
        resetLiveActivityThrottle()
        emitFormalTrace(action: "PauseWorkout")
    }

    func resumeWorkout() {
        guard !isTerminatingSession else { return }
        guard case .paused = state else { return }
        let resumedAt = now()

        do {
            try metricsSource.start(from: resumedAt)
        } catch {
            lastError = .unableToStart(error.localizedDescription)
            return
        }

        if let pauseStartedAt = run.pauseStartedAt {
            run.totalPausedDuration += max(resumedAt.timeIntervalSince(pauseStartedAt), 0)
            run.pauseStartedAt = nil
        }
        lastError = nil
        stateMachine.send(.resume)
        resetLiveActivityThrottle()
        emitFormalTrace(action: "ResumeWorkout")
        startMetricsLoop()
    }

    func finishWorkout() async {
        guard !isTerminatingSession else { return }
        guard let session = activeSession else {
            lastError = .sessionUnavailable
            return
        }
        isTerminatingSession = true
        defer { isTerminatingSession = false }

        let endTime = max(now(), session.startTime)
        let saved = save(session, or: WorkoutSessionError.saveFailed) {
            captureLatestMetrics()
            session.endTime = endTime
            session.updatedAt = endTime
            if let metrics {
                session.steps = metrics.steps
                session.distance = metrics.distance
                session.activeCalories = metrics.calories
            }
            markPendingExport(session)
        }
        guard saved else { return }

        await endLiveMetrics(discarded: false)
        run.pauseStartedAt = nil
        lastError = nil
        resetLiveActivityThrottle()
        emitFormalTrace(action: "FinishWorkoutBegin")

        await reconcileHealthKitExport(for: session)

        let summary = WorkoutSummary(
            type: session.type,
            startTime: session.startTime,
            endTime: session.endTime ?? endTime,
            steps: session.steps,
            distance: session.distance,
            activeCalories: session.activeCalories
        )
        stateMachine.send(.finish(summary: summary))
        resetSession()
        isTerminatingSession = false
        emitFormalTrace(action: "FinishWorkoutCommit")
    }

    func finishRecoverableWorkout() async {
        guard !isTerminatingSession else { return }
        guard let session = recoverableSession else {
            lastError = .sessionUnavailable
            return
        }
        isTerminatingSession = true
        defer { isTerminatingSession = false }

        let lastCheckpoint = max(session.updatedAt, session.startTime)
        let saved = save(session, or: WorkoutSessionError.saveFailed) {
            session.endTime = lastCheckpoint
            session.updatedAt = lastCheckpoint
            markPendingExport(session)
        }
        guard saved else { return }

        await liveActivityManager.end(discarded: false)
        lastError = nil
        await reconcileHealthKitExport(for: session)
        loadRecoverableSession()
    }

    func discardRecoverableWorkout() async {
        guard !isTerminatingSession else { return }
        guard let session = recoverableSession else {
            lastError = .sessionUnavailable
            return
        }
        isTerminatingSession = true
        defer { isTerminatingSession = false }

        guard softDelete(session) else { return }

        await liveActivityManager.end(discarded: true)
        lastError = nil
        loadRecoverableSession()
    }

    func discardWorkout() async {
        guard !isTerminatingSession else { return }
        guard let session = activeSession else {
            lastError = .sessionUnavailable
            return
        }
        isTerminatingSession = true
        defer { isTerminatingSession = false }

        guard softDelete(session) else { return }

        await endLiveMetrics(discarded: true)
        lastError = nil
        stateMachine.send(.discard)
        resetSession()
    }

    func refreshMetrics() async {
        guard !isTerminatingSession else { return }
        guard case .active = state else { return }
        do {
            let snapshot = try await metricsSource.snapshot()
            await updateMetrics(from: snapshot)
        } catch let error as MotionError {
            if case .noData = error {
                return
            }
            lastError = .metricsUnavailable
        } catch {
            lastError = .metricsUnavailable
        }
    }

    func emitFormalTrace(action: String?) {
        guard let formalTraceObserver else { return }
        let phaseString = switch state {
        case .idle: "idle"
        case .preparing: "preparing"
        case .active: "active"
        case .paused: "paused"
        case .completed: "completed"
        case .failed: "failed"
        }
        let settledCompleted: Bool = if case .completed = state {
            true
        } else {
            isTerminatingSession
        }
        let activeSessionsCount = (!isTerminatingSession && activeSession != nil) ? 1 : 0
        formalTraceObserver(FormalTraceObservation(
            action: action,
            state: [
                "cleanupDone": .bool(orphanCleanupCompleted),
                "isStarting": .bool(isStartingSession),
                "phase": .string(phaseString),
                "activeSessions": .int(activeSessionsCount),
                "isTerminating": .bool(isTerminatingSession),
                "inFlightThrottleGen": .int(Int(inFlightThrottleGeneration)),
                "throttleGen": .int(Int(liveActivityThrottleGeneration % 3) + 1),
                "throttleSet": .bool(lastLiveActivityUpdate != nil),
                "settledCompleted": .bool(settledCompleted)
            ]
        ))
    }
}

private extension WorkoutSessionController {
    func loadRecoverableSession() {
        let predicate = #Predicate<WorkoutSession> { session in
            session.endTime == nil && session.deletedAt == nil
        }
        var descriptor = FetchDescriptor<WorkoutSession>(
            predicate: predicate,
            sortBy: [SortDescriptor(\WorkoutSession.updatedAt, order: .reverse)]
        )
        descriptor.fetchLimit = 1

        do {
            recoverableSession = try fetchRecoverableSession(modelContext, descriptor)
            recoveryLookupSucceeded = true
        } catch {
            recoverableSession = nil
            recoveryLookupSucceeded = false
            lastError = .sessionUnavailable
            Loggers.workouts.error("workout.recovery_fetch_failed", metadata: [
                "error": error.localizedDescription
            ])
        }
    }

    /// Returns whether a new workout had to wait for the previous launch's Live Activities to end.
    func awaitOrphanedActivityCleanup() async -> Bool {
        guard !orphanCleanupCompleted else { return false }
        isStartingSession = true
        defer { isStartingSession = false }
        emitFormalTrace(action: "StartWorkoutEnter")
        await orphanedActivityCleanup?.value
        orphanedActivityCleanup = nil
        return true
    }

    /// Persists a new session in `.preparing`, unless one is live or an unfinished one awaits recovery.
    func beginSession(type: WorkoutType, targetSteps: Int?) -> WorkoutSession? {
        if !recoveryLookupSucceeded {
            loadRecoverableSession()
        }
        guard recoveryLookupSucceeded, recoverableSession == nil else { return nil }
        guard activeSession == nil else {
            isPresenting = true
            return nil
        }

        resetState()
        let startTime = now()
        let session = WorkoutSession(type: type, startTime: startTime)
        modelContext.insert(session)

        do {
            try saveModelContext(modelContext)
        } catch {
            modelContext.delete(session)
            lastError = .saveFailed(error.localizedDescription)
            return nil
        }

        activeSession = session
        workoutType = type
        metrics = WorkoutMetrics.initial(startTime: startTime, targetSteps: targetSteps)
        isExpeditionModeActive = isExpeditionModeEnabled()
        stateMachine.send(.start)
        return session
    }

    /// `.preparing` to `.active`: authorization, then metrics, then the Live Activity. Each suspension is
    /// followed by a check that this session is still the one being prepared or running.
    func prepare(_ session: WorkoutSession) async {
        do {
            try await healthKitService.requestAuthorization()
        } catch {
            Loggers.health.warning("workout.authorization_failed", metadata: ["error": error.localizedDescription])
        }
        guard isCurrentPreparingSession(session) else { return }

        do {
            try metricsSource.start(from: session.startTime)
        } catch {
            lastError = .unableToStart(error.localizedDescription)
            stateMachine.send(.error(.unableToStart))
            discardSessionAfterFailure()
            return
        }

        stateMachine.send(.prepared)
        emitFormalTrace(action: "PromotePreparingToActive")
        liveActivityManager.start(type: session.type)
        await refreshMetrics()
        guard !isTerminatingSession, case .active = state, activeSession?.id == session.id else { return }
        startMetricsLoop(delayFirstRefresh: true)
    }

    /// Applies `changes` and saves them. A failed save restores the session and reports `failure`.
    func save(
        _ session: WorkoutSession,
        or failure: (String) -> WorkoutSessionError,
        changes: () -> Void
    ) -> Bool {
        let checkpoint = WorkoutSessionCheckpoint(session)
        changes()
        do {
            try saveModelContext(modelContext)
            return true
        } catch {
            checkpoint.restore(session)
            lastError = failure(error.localizedDescription)
            return false
        }
    }

    func softDelete(_ session: WorkoutSession) -> Bool {
        let discardedAt = now()
        return save(session, or: WorkoutSessionError.discardFailed) {
            session.deletedAt = discardedAt
            session.updatedAt = discardedAt
        }
    }

    func markPendingExport(_ session: WorkoutSession) {
        session.healthKitExportState = .pending
        _ = session.stableHealthKitExportIdentifier
        session.healthKitExportLastFailureAt = nil
        session.healthKitExportLastErrorCode = nil
    }

    func reconcileHealthKitExport(for session: WorkoutSession) async {
        let result: Result<HealthKitWorkoutSaveOutcome, any Error>
        do {
            result = .success(try await healthKitService.saveWorkout(session))
        } catch {
            Loggers.health.warning("workout.healthkit_save_failed", metadata: ["error": error.localizedDescription])
            result = .failure(error)
        }
        session.applyHealthKitExport(result, at: now())

        if session.healthKitExportState != .pending || session.healthKitExportFailureCount > 0 {
            do {
                try saveModelContext(modelContext)
            } catch {
                Loggers.workouts.error("workout.healthkit_id_persist_failed", metadata: [
                    "error": error.localizedDescription
                ])
                lastError = .saveFailed(error.localizedDescription)
            }
        }
    }

    func startMetricsLoop(delayFirstRefresh: Bool = false) {
        updateTask?.cancel()
        updateTask = Task { [weak self] in
            guard let self else { return }
            var shouldDelay = delayFirstRefresh
            while !Task.isCancelled {
                if shouldDelay {
                    shouldDelay = false
                } else {
                    await self.refreshMetrics()
                }
                do {
                    try await Task.sleep(for: .seconds(self.metricsRefreshIntervalSeconds))
                } catch is CancellationError {
                    break
                } catch {
                    Loggers.workouts.error("workout.metrics_loop_sleep_failed", metadata: [
                        "error": error.localizedDescription
                    ])
                    break
                }
            }
        }
    }

    func updateMetrics(from snapshot: PedometerSnapshot) async {
        guard !isTerminatingSession, case .active = state else { return }
        guard let metrics = applyMetrics(from: snapshot) else { return }
        let updateDate = metrics.lastUpdated

        if shouldPersistMetrics() {
            do {
                try saveModelContext(modelContext)
                run.lastPersistedAt = updateDate
            } catch {
                Loggers.workouts.error("workout.metrics_save_failed", metadata: ["error": error.localizedDescription])
            }
        }

        if shouldUpdateLiveActivity(steps: metrics.steps, at: updateDate) {
            let throttleGen = liveActivityThrottleGeneration
            inFlightThrottleGeneration = (throttleGen % 3) + 1
            emitFormalTrace(action: "BeginLiveActivityUpdate")
            let distanceKilometers = metrics.distance / 1000
            await liveActivityManager.update(
                steps: metrics.steps,
                distance: distanceKilometers,
                calories: metrics.calories
            )
            inFlightThrottleGeneration = 0
            // Ignore a stalled pre-pause update that completes after throttle reset or state change.
            if throttleGen == liveActivityThrottleGeneration,
               !isTerminatingSession,
               case .active = state {
                lastLiveActivityUpdate = (updateDate, metrics.steps)
            }
            emitFormalTrace(action: "CommitLiveActivityUpdate")
        }
    }

    func captureLatestMetrics() {
        guard case .active = state, let snapshot = metricsSource.currentSnapshot() else { return }
        // Capture the source's latest callback before a segment ends, without suspending the transition.
        _ = applyMetrics(from: snapshot)
    }

    func applyMetrics(from snapshot: PedometerSnapshot) -> WorkoutMetrics? {
        guard let session = activeSession, var metrics else { return nil }

        let totalSteps = run.accumulatedSteps + snapshot.steps
        let totalDistance = run.accumulatedDistance + snapshot.distance
        let calories = Double(totalSteps) * AppConstants.Metrics.caloriesPerStep
        lastError = nil
        metrics.steps = totalSteps
        metrics.distance = totalDistance
        metrics.calories = calories
        let updateDate = now()
        metrics.lastUpdated = updateDate
        self.metrics = metrics

        session.steps = totalSteps
        session.distance = totalDistance
        session.activeCalories = calories
        session.updatedAt = updateDate
        return metrics
    }

    func shouldPersistMetrics() -> Bool {
        guard let lastPersistedAt = run.lastPersistedAt else { return true }
        return now().timeIntervalSince(lastPersistedAt) >= 60
    }

    func shouldUpdateLiveActivity(steps: Int, at updateDate: Date) -> Bool {
        guard let last = lastLiveActivityUpdate else { return true }
        return updateDate.timeIntervalSince(last.at) >= Self.liveActivityUpdateInterval ||
            abs(steps - last.steps) >= Self.liveActivityStepDelta
    }

    func resetLiveActivityThrottle() {
        lastLiveActivityUpdate = nil
        liveActivityThrottleGeneration &+= 1
    }

    func endLiveMetrics(discarded: Bool) async {
        updateTask?.cancel()
        metricsSource.stop()
        // Updates are throttled, so the card can lag the session by up to the cadence. A finished workout's card
        // stays on the Lock Screen, so publish the final numbers before ending it.
        if !discarded, let metrics {
            await liveActivityManager.update(
                steps: metrics.steps,
                distance: metrics.distance / 1000,
                calories: metrics.calories
            )
        }
        await liveActivityManager.end(discarded: discarded)
    }

    func resetState() {
        let wasResettableTerminalState: Bool = switch state {
        case .completed, .failed: true
        default: false
        }
        lastError = nil
        run = RunProgress()
        lastLiveActivityUpdate = nil
        inFlightThrottleGeneration = 0
        isExpeditionModeActive = false
        stateMachine = WorkoutStateMachine()
        if wasResettableTerminalState {
            emitFormalTrace(action: "ResetCompleted")
        }
    }

    func resetSession() {
        updateTask?.cancel()
        updateTask = nil
        metricsSource.stop()
        activeSession = nil
        workoutType = nil
        metrics = nil
        run = RunProgress()
        // A finish retired the throttle token when it began; a second bump here would skip one.
        if case .completed = state {
            lastLiveActivityUpdate = nil
        } else {
            resetLiveActivityThrottle()
        }
        isExpeditionModeActive = false
        isPresenting = false
    }

    func discardSessionAfterFailure() {
        guard let session = activeSession else { return }
        let startupError = lastError
        session.deletedAt = now()
        session.updatedAt = now()
        do {
            try saveModelContext(modelContext)
        } catch {
            Loggers.workouts.error("workout.session_discard_save_failed", metadata: [
                "error": error.localizedDescription
            ])
        }
        resetSession()
        resetState()
        lastError = startupError
    }

    func isCurrentPreparingSession(_ session: WorkoutSession) -> Bool {
        guard !isTerminatingSession else { return false }
        guard activeSession === session else { return false }
        guard session.endTime == nil, session.deletedAt == nil else { return false }
        guard case .preparing = state else { return false }
        return true
    }
}

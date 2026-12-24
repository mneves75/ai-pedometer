import Foundation
import HealthKit
import Observation
import SwiftData

enum SyncPolicy {
    /// Initial full sync window (30 days)
    static let coldStartDayCount = 30
    static let coldStartWindow: TimeInterval = TimeInterval(coldStartDayCount * 24 * 60 * 60)
    
    /// Overlap period for incremental syncs to catch late-arriving samples
    static let incrementalOverlap: TimeInterval = 1 * 24 * 60 * 60
    
    /// Minimum interval between automatic foreground syncs
    static let foregroundMinInterval: TimeInterval = 6 * 60 * 60
    
    /// Window for pull-to-refresh operations
    static let pullToRefreshDayCount = 7

}

// MARK: - Sync State

/// Persisted sync state for deterministic behavior across app launches.
enum SyncStateKey: String {
    case lastSyncDate = "aipedometer.sync.lastSyncDate"
    case lastColdStartDate = "aipedometer.sync.lastColdStartDate"
    case syncVersion = "aipedometer.sync.version"
}

private enum SyncKind {
    case coldStart, incremental, pullToRefresh

    var skippedEvent: StaticString {
        switch self {
        case .coldStart: "sync.cold_start_skipped"
        case .incremental: "sync.incremental_skipped"
        case .pullToRefresh: "sync.pull_to_refresh_skipped"
        }
    }

    var beginEvent: StaticString {
        switch self {
        case .coldStart: "sync.cold_start_begin"
        case .incremental: "sync.incremental_begin"
        case .pullToRefresh: "sync.pull_to_refresh_begin"
        }
    }

    var completeEvent: StaticString {
        switch self {
        case .coldStart: "sync.cold_start_complete"
        case .incremental: "sync.incremental_complete"
        case .pullToRefresh: "sync.pull_to_refresh_complete"
        }
    }
}

// MARK: - Implementation

@Observable
@MainActor
final class HealthKitSyncService {
    private let healthKitService: any HealthKitServiceProtocol
    private let modelContext: ModelContext
    private let userDefaults: UserDefaults
    private let calendar: Calendar
    private let goalService: GoalService
    @ObservationIgnored private let now: @MainActor () -> Date
    
    /// Current sync version - increment when sync logic changes materially
    private static let currentSyncVersion = 2
    private static let workoutExportBatchLimit = 20
    
    init(
        healthKitService: any HealthKitServiceProtocol,
        modelContext: ModelContext,
        goalService: GoalService,
        userDefaults: UserDefaults = .standard,
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping @MainActor () -> Date = { .now }
    ) {
        self.healthKitService = healthKitService
        self.modelContext = modelContext
        self.goalService = goalService
        self.userDefaults = userDefaults
        self.calendar = calendar
        self.now = now
    }

    /// Selects the appropriate automatic sync without throttling durable workout retries.
    @discardableResult
    func performAutomaticSync() async throws -> Bool {
        if needsColdStartSync() {
            try await performColdStartSync()
            return true
        } else if shouldPerformForegroundSync() {
            try await performIncrementalSync()
            return true
        } else {
            try await reconcilePendingWorkoutExports()
            return false
        }
    }
    
    /// Initial full sync for new installs or after data reset: 30 days of history.
    func performColdStartSync() async throws {
        try await performSync(.coldStart)
    }

    /// Since the last sync, with a 1-day overlap to catch late-arriving HealthKit samples.
    func performIncrementalSync() async throws {
        try await performSync(.incremental)
    }

    /// User-initiated refresh covering the last 7 days.
    func performPullToRefresh() async throws {
        try await performSync(.pullToRefresh)
    }

    private func performSync(_ kind: SyncKind) async throws {
        guard isSyncEnabled else {
            Loggers.sync.info(kind.skippedEvent, metadata: ["reason": "sync_disabled"])
            return
        }
        try await ensureAuthorization()
        guard isSyncEnabled else { return }

        let now = now()
        let startDate = windowStart(for: kind, endingAt: now)
        Loggers.sync.info(kind.beginEvent, metadata: [
            "from": startDate.ISO8601Format(),
            "to": now.ISO8601Format()
        ])

        try await syncDailyRecords(from: startDate, to: now)
        guard isSyncEnabled else { return }
        try await exportPendingWorkouts()
        guard isSyncEnabled else { return }

        if kind == .coldStart {
            userDefaults.set(now.timeIntervalSince1970, forKey: SyncStateKey.lastColdStartDate.rawValue)
            userDefaults.set(Self.currentSyncVersion, forKey: SyncStateKey.syncVersion.rawValue)
        }
        userDefaults.set(now.timeIntervalSince1970, forKey: SyncStateKey.lastSyncDate.rawValue)
        Loggers.sync.info(kind.completeEvent)
    }

    private func windowStart(for kind: SyncKind, endingAt now: Date) -> Date {
        switch kind {
        case .coldStart:
            startDate(endingAt: now, dayCount: SyncPolicy.coldStartDayCount)
        case .incremental:
            (lastSyncDate ?? now.addingTimeInterval(-SyncPolicy.coldStartWindow))
                .addingTimeInterval(-SyncPolicy.incrementalOverlap)
        case .pullToRefresh:
            startDate(endingAt: now, dayCount: SyncPolicy.pullToRefreshDayCount)
        }
    }

    /// Retries only durable workout exports, suitable for a short background refresh.
    func reconcilePendingWorkoutExports() async throws {
        guard isSyncEnabled else {
            Loggers.sync.info("sync.workout_reconciliation_skipped", metadata: ["reason": "sync_disabled"])
            return
        }
        guard try hasPendingWorkoutExports() else {
            Loggers.sync.info("sync.workout_reconciliation_skipped", metadata: ["reason": "no_pending_exports"])
            return
        }
        try await ensureAuthorization()
        guard isSyncEnabled else { return }
        try await exportPendingWorkouts()
    }

    private func hasPendingWorkoutExports() throws -> Bool {
        let descriptor = Self.pendingWorkoutExportDescriptor(fetchLimit: 1)
        return try modelContext.fetchCount(descriptor) > 0
    }

    static func pendingWorkoutExportDescriptor(fetchLimit: Int? = nil) -> FetchDescriptor<WorkoutSession> {
        let pendingState = HealthKitWorkoutExportState.pending.rawValue
        let predicate = #Predicate<WorkoutSession> { session in
            if session.healthKitExportStateRaw == pendingState {
                if session.endTime != nil {
                    session.deletedAt == nil && session.healthKitWorkoutID == nil
                } else {
                    false
                }
            } else {
                false
            }
        }
        var descriptor = FetchDescriptor<WorkoutSession>(
            predicate: predicate,
            sortBy: [
                SortDescriptor(\WorkoutSession.healthKitExportLastFailureAt, order: .forward),
                SortDescriptor(\WorkoutSession.updatedAt, order: .forward)
            ]
        )
        if let fetchLimit {
            descriptor.fetchLimit = fetchLimit
        }
        return descriptor
    }

    static func pendingWorkoutExportBatchDescriptor() -> FetchDescriptor<WorkoutSession> {
        pendingWorkoutExportDescriptor(fetchLimit: workoutExportBatchLimit)
    }
    
    // MARK: - Foreground Sync Check
    
    /// Returns true if enough time has passed since last sync.
    func shouldPerformForegroundSync() -> Bool {
        guard isSyncEnabled else { return false }
        guard let lastSync = lastSyncDate else { return true }
        let elapsed = now().timeIntervalSince(lastSync)
        return elapsed >= SyncPolicy.foregroundMinInterval
    }

    private func startDate(endingAt endDate: Date, dayCount: Int) -> Date {
        let endDay = calendar.startOfDay(for: endDate)
        return calendar.date(byAdding: .day, value: -(dayCount - 1), to: endDay) ?? endDay
    }
    
    /// Returns true if cold start sync is needed.
    func needsColdStartSync() -> Bool {
        guard isSyncEnabled else { return false }
        let storedVersion = userDefaults.integer(forKey: SyncStateKey.syncVersion.rawValue)
        if storedVersion < Self.currentSyncVersion { return true }
        
        let lastColdStart = userDefaults.double(forKey: SyncStateKey.lastColdStartDate.rawValue)
        return lastColdStart == 0
    }
    
    // MARK: - Private Helpers
    
    private var lastSyncDate: Date? {
        let timestamp = userDefaults.double(forKey: SyncStateKey.lastSyncDate.rawValue)
        return timestamp > 0 ? Date(timeIntervalSince1970: timestamp) : nil
    }

    private var isSyncEnabled: Bool {
        HealthKitSyncSettings.isEnabled(userDefaults: userDefaults)
    }

    private func ensureAuthorization() async throws {
        do {
            try await healthKitService.requestAuthorization()
        } catch {
            Loggers.health.warning("healthkit.authorization_failed_for_sync", metadata: [
                "error": error.localizedDescription
            ])
            throw error
        }
    }
    
    private func syncDailyRecords(from startDate: Date, to endDate: Date) async throws {
        guard isSyncEnabled else { return }
        let currentGoal = goalService.currentGoal
        let settings = ActivitySettings.current(userDefaults: userDefaults)

        let summaries = try await healthKitService.fetchDailySummaries(
            from: startDate,
            to: endDate,
            activityMode: settings.activityMode,
            distanceMode: settings.distanceMode,
            manualStepLength: settings.manualStepLength,
            dailyGoal: currentGoal
        )
        guard isSyncEnabled else { return }

        let normalizedStart = calendar.startOfDay(for: startDate)
        let normalizedEnd = calendar.startOfDay(for: endDate)
        let endExclusive = calendar.date(byAdding: .day, value: 1, to: normalizedEnd) ?? endDate
        let predicate = #Predicate<DailyStepRecord> { record in
            record.date >= normalizedStart && record.date < endExclusive
        }
        let existingRecords = try modelContext.fetch(FetchDescriptor<DailyStepRecord>(predicate: predicate))
        let recordsByDay = Dictionary(grouping: existingRecords) { calendar.startOfDay(for: $0.date) }

        for summary in summaries {
            let goalForDay = goalService.goal(forDayContaining: summary.date) ?? currentGoal
            let calories = Double(summary.steps) * AppConstants.Metrics.caloriesPerStep

            upsertDailyRecord(
                date: summary.date,
                steps: summary.steps,
                distance: summary.distance,
                floors: summary.floors,
                calories: calories,
                goal: goalForDay,
                existingRecords: recordsByDay[calendar.startOfDay(for: summary.date)] ?? []
            )
        }

        try modelContext.save()
    }
    
    private func upsertDailyRecord(
        date: Date,
        steps: Int,
        distance: Double,
        floors: Int,
        calories: Double,
        goal: Int,
        existingRecords: [DailyStepRecord]
    ) {
        let normalizedDate = calendar.startOfDay(for: date)

        if let existing = existingRecords
            .filter({ $0.deletedAt == nil })
            .max(by: { $0.updatedAt < $1.updatedAt }) {
            // Update existing - HealthKit always wins
            existing.steps = steps
            existing.distance = distance
            existing.floorsAscended = floors
            existing.activeCalories = calories
            existing.goalSteps = goal
            existing.updatedAt = Date.now
        } else if existingRecords.isEmpty {
            // Create new
            let record = DailyStepRecord(
                date: normalizedDate,
                steps: steps,
                distance: distance,
                floorsAscended: floors,
                floorsDescended: 0,
                activeCalories: calories,
                goalSteps: goal,
                source: .combined
            )
            modelContext.insert(record)
        }
    }
    
    private func exportPendingWorkouts() async throws {
        guard isSyncEnabled else { return }
        let pending: [WorkoutSession] = try modelContext.fetch(Self.pendingWorkoutExportBatchDescriptor())
        var exportedCount = 0
        var deferredCount = 0
        var notRequiredCount = 0
        var failedCount = 0

        for session in pending {
            try Task.checkCancellation()
            guard isSyncEnabled else { return }
            if session.healthKitWorkoutID != nil {
                continue
            }
            session.healthKitExportState = HealthKitWorkoutExportState.pending
            _ = session.stableHealthKitExportIdentifier
            try modelContext.save()

            let result: Result<HealthKitWorkoutSaveOutcome, any Error>
            do {
                result = .success(try await healthKitService.saveWorkout(session))
            } catch let error as CancellationError {
                throw error
            } catch {
                result = .failure(error)
            }
            session.applyHealthKitExport(result, at: now())
            switch result {
            case .success(.exported): exportedCount += 1
            case .success(.deferred): deferredCount += 1
            case .success(.notRequired): notRequiredCount += 1
            case .failure: failedCount += 1
            }
            try modelContext.save()
        }

        Loggers.sync.info("sync.workout_exports_reconciled", metadata: [
            "pending": "\(pending.count)",
            "exported": "\(exportedCount)",
            "deferred": "\(deferredCount)",
            "not_required": "\(notRequiredCount)",
            "failed": "\(failedCount)"
        ])
    }
}

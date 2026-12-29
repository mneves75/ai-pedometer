import Foundation
import SwiftData
import Testing

@testable import AIPedometer

// MARK: - SyncStateKey Tests

@Suite("SyncStateKey Tests")
struct SyncStateKeyTests {
    
    @Test("Keys have correct raw values")
    func keysHaveCorrectRawValues() {
        #expect(SyncStateKey.lastSyncDate.rawValue == "aipedometer.sync.lastSyncDate")
        #expect(SyncStateKey.lastColdStartDate.rawValue == "aipedometer.sync.lastColdStartDate")
        #expect(SyncStateKey.syncVersion.rawValue == "aipedometer.sync.version")
    }
}

// MARK: - HealthKitSyncService Tests

@Suite("HealthKitSyncService Tests")
@MainActor
struct HealthKitSyncServiceTests {
    @Test("Outstanding daily reads preserve history, pending exports and sync markers when disabled",
          arguments: ["cold", "incremental", "refresh"], [false, true])
    func outstandingDailyReadRespectsSyncPreference(operation: String, disableWhileReading: Bool) async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.mainContext
        let goalService = GoalService(persistence: persistence)
        let suiteName = "HealthKitSyncServiceTests-transition-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: AppConstants.UserDefaultsKeys.healthKitSyncEnabled)
        let priorSyncDate = Date(timeIntervalSince1970: 1_000)
        defaults.set(priorSyncDate.timeIntervalSince1970, forKey: SyncStateKey.lastSyncDate.rawValue)
        defaults.set(priorSyncDate.timeIntervalSince1970, forKey: SyncStateKey.lastColdStartDate.rawValue)
        defaults.set(2, forKey: SyncStateKey.syncVersion.rawValue)
        let today = Calendar.autoupdatingCurrent.startOfDay(for: .now)
        let history = DailyStepRecord(
            date: today, steps: 123, distance: 10, floorsAscended: 0,
            floorsDescended: 0, activeCalories: 5, goalSteps: 10_000, source: .combined
        )
        let workout = WorkoutSession(
            type: .outdoorWalk, startTime: .now.addingTimeInterval(-600),
            endTime: .now, healthKitExportState: .pending
        )
        let snapshot = AIContextSnapshot(last7DaysSteps: [123], currentStreak: 7)
        snapshot.lastUpdated = priorSyncDate
        context.insert(history)
        context.insert(workout)
        context.insert(snapshot)
        try context.save()
        let gate = HealthKitReadGate()
        let healthKit = SuspendedSummaryHealthKitService(gate: gate, date: today)
        let service = HealthKitSyncService(
            healthKitService: healthKit, modelContext: context,
            goalService: goalService, userDefaults: defaults
        )

        let sync = Task {
            switch operation {
            case "cold": try await service.performColdStartSync()
            case "incremental": try await service.performIncrementalSync()
            default: try await service.performPullToRefresh()
            }
        }
        await gate.waitUntilSuspended()
        if disableWhileReading {
            defaults.set(false, forKey: AppConstants.UserDefaultsKeys.healthKitSyncEnabled)
        }
        gate.release()
        try await sync.value

        let records = try context.fetch(FetchDescriptor<DailyStepRecord>())
        #expect(records.count == 1)
        #expect(history.deletedAt == nil)
        #expect(history.steps == (disableWhileReading ? 123 : 9_999))
        #expect(workout.deletedAt == nil)
        #expect(workout.healthKitExportState == (disableWhileReading ? .pending : .exported))
        #expect(healthKit.saveWorkoutCallCount == (disableWhileReading ? 0 : 1))
        #expect(defaults.integer(forKey: SyncStateKey.syncVersion.rawValue) == 2)
        if disableWhileReading {
            #expect(snapshot.last7DaysSteps == [123])
            #expect(snapshot.lastUpdated == priorSyncDate)
            #expect(workout.healthKitWorkoutID == nil)
            #expect(defaults.double(forKey: SyncStateKey.lastSyncDate.rawValue) == priorSyncDate.timeIntervalSince1970)
            #expect(defaults.double(forKey: SyncStateKey.lastColdStartDate.rawValue) == priorSyncDate.timeIntervalSince1970)
        } else {
            #expect(workout.healthKitWorkoutID != nil)
            #expect(defaults.double(forKey: SyncStateKey.lastSyncDate.rawValue) > priorSyncDate.timeIntervalSince1970)
        }
    }

    @Test("Pending workout export descriptor is bounded and excludes ineligible rows")
    func pendingWorkoutExportDescriptorIsBoundedAndSelective() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.mainContext
        let eligible = WorkoutSession(
            type: .outdoorWalk,
            startTime: .now.addingTimeInterval(-600),
            endTime: .now,
            healthKitExportState: .pending
        )
        let notRequired = WorkoutSession(
            type: .outdoorWalk,
            startTime: .now.addingTimeInterval(-1_200),
            endTime: .now,
            healthKitExportState: .notRequired
        )
        let unfinished = WorkoutSession(
            type: .outdoorWalk,
            startTime: .now,
            healthKitExportState: .pending
        )
        context.insert(eligible)
        context.insert(notRequired)
        context.insert(unfinished)
        try context.save()

        let descriptor = HealthKitSyncService.pendingWorkoutExportDescriptor(fetchLimit: 1)
        let fetched = try context.fetch(descriptor)

        #expect(descriptor.fetchLimit == 1)
        #expect(fetched.count == 1)
        #expect(fetched.first === eligible)
    }

    @Test("Production pending workout export descriptor applies the batch limit")
    func pendingWorkoutExportBatchDescriptorIsBounded() {
        let descriptor = HealthKitSyncService.pendingWorkoutExportBatchDescriptor()

        #expect(descriptor.fetchLimit == 20)
        #expect(descriptor.sortBy.count == 2)
    }

    @Test("Automatic sync retries pending workouts even inside the foreground throttle window")
    func automaticSyncRetriesPendingWorkoutInsideThrottleWindow() async throws {
        let (service, mockHealthKit, userDefaults, modelContext) = makeTestEnvironment()
        let workout = WorkoutSession(
            type: .outdoorWalk,
            startTime: .now.addingTimeInterval(-600),
            endTime: .now,
            healthKitExportState: .pending
        )
        modelContext.insert(workout)
        try modelContext.save()
        userDefaults.set(Date.now.timeIntervalSince1970, forKey: SyncStateKey.lastSyncDate.rawValue)
        userDefaults.set(Date.now.timeIntervalSince1970, forKey: SyncStateKey.lastColdStartDate.rawValue)
        userDefaults.set(2, forKey: SyncStateKey.syncVersion.rawValue)

        let performedFullSync = try await service.performAutomaticSync()

        #expect(performedFullSync == false)
        #expect(mockHealthKit.authorizationRequested == true)
        #expect(mockHealthKit.saveWorkoutCallCount == 1)
        #expect(workout.healthKitExportState == .exported)
        #expect(workout.healthKitWorkoutID != nil)
    }

    @Test("Automatic sync inside the throttle avoids HealthKit authorization without pending workouts")
    func automaticSyncWithoutPendingWorkoutSkipsAuthorization() async throws {
        let (service, mockHealthKit, userDefaults, _) = makeTestEnvironment()
        userDefaults.set(Date.now.timeIntervalSince1970, forKey: SyncStateKey.lastSyncDate.rawValue)
        userDefaults.set(Date.now.timeIntervalSince1970, forKey: SyncStateKey.lastColdStartDate.rawValue)
        userDefaults.set(2, forKey: SyncStateKey.syncVersion.rawValue)

        let performedFullSync = try await service.performAutomaticSync()

        #expect(performedFullSync == false)
        #expect(mockHealthKit.authorizationRequested == false)
        #expect(mockHealthKit.saveWorkoutCallCount == 0)
    }

    @Test("Incremental sync retries durable pending workouts and marks success")
    func incrementalSyncRetriesPendingWorkout() async throws {
        let (service, mockHealthKit, userDefaults, modelContext) = makeTestEnvironment()
        let workout = WorkoutSession(
            type: .outdoorWalk,
            startTime: .now.addingTimeInterval(-1_800),
            endTime: .now,
            steps: 2_000
        )
        workout.healthKitExportState = .pending
        modelContext.insert(workout)
        try modelContext.save()
        userDefaults.set(Date.now.timeIntervalSince1970, forKey: SyncStateKey.lastSyncDate.rawValue)
        mockHealthKit.workoutIDToAssign = UUID()

        try await service.performIncrementalSync()

        #expect(mockHealthKit.saveWorkoutCallCount == 1)
        #expect(workout.healthKitExportState == .exported)
        #expect(workout.healthKitWorkoutID == mockHealthKit.workoutIDToAssign)
        #expect(workout.healthKitExportLastFailureAt == nil)
    }

    @Test("Deferred workout export remains pending without recording a failure")
    func deferredWorkoutExportRemainsPending() async throws {
        let (service, mockHealthKit, userDefaults, modelContext) = makeTestEnvironment()
        let workout = WorkoutSession(
            type: .outdoorWalk,
            startTime: .now.addingTimeInterval(-1_800),
            endTime: .now,
            healthKitExportState: .pending
        )
        modelContext.insert(workout)
        try modelContext.save()
        userDefaults.set(Date.now.timeIntervalSince1970, forKey: SyncStateKey.lastSyncDate.rawValue)
        mockHealthKit.saveWorkoutOutcomeToReturn = .deferred

        try await service.performIncrementalSync()

        #expect(mockHealthKit.saveWorkoutCallCount == 1)
        #expect(workout.healthKitExportState == .pending)
        #expect(workout.healthKitWorkoutID == nil)
        #expect(workout.healthKitExportFailureCount == 0)
    }

    @Test("Not-required workout export is explicit and never invents an identifier")
    func notRequiredWorkoutExportIsExplicit() async throws {
        let (service, mockHealthKit, userDefaults, modelContext) = makeTestEnvironment()
        let workout = WorkoutSession(
            type: .outdoorWalk,
            startTime: .now.addingTimeInterval(-1_800),
            endTime: .now,
            healthKitExportState: .pending
        )
        modelContext.insert(workout)
        try modelContext.save()
        userDefaults.set(Date.now.timeIntervalSince1970, forKey: SyncStateKey.lastSyncDate.rawValue)
        mockHealthKit.saveWorkoutOutcomeToReturn = .notRequired

        try await service.performIncrementalSync()

        #expect(mockHealthKit.saveWorkoutCallCount == 1)
        #expect(workout.healthKitExportState == .notRequired)
        #expect(workout.healthKitWorkoutID == nil)
        #expect(workout.healthKitExportFailureCount == 0)
    }

    @Test("Retry after remote commit reuses the stable identifier instead of duplicating")
    func retryAfterRemoteCommitIsIdempotent() async throws {
        let (service, mockHealthKit, userDefaults, modelContext) = makeTestEnvironment()
        let workout = WorkoutSession(type: .outdoorWalk, startTime: .now.addingTimeInterval(-600), endTime: .now)
        workout.healthKitExportState = .pending
        modelContext.insert(workout)
        try modelContext.save()
        userDefaults.set(Date.now.timeIntervalSince1970, forKey: SyncStateKey.lastSyncDate.rawValue)

        try await service.performIncrementalSync()
        let firstID = workout.healthKitWorkoutID
        workout.healthKitWorkoutID = nil
        workout.healthKitExportState = .pending
        try modelContext.save()
        try await service.performIncrementalSync()

        #expect(mockHealthKit.saveWorkoutCallCount == 2)
        #expect(mockHealthKit.createdWorkoutCount == 1)
        #expect(workout.healthKitWorkoutID == firstID)
        #expect(workout.healthKitExportState == .exported)
    }

    @Test("Revoked authorization preserves pending workout without local data loss")
    func revokedAuthorizationPreservesPendingWorkout() async throws {
        let (service, mockHealthKit, userDefaults, modelContext) = makeTestEnvironment()
        let workout = WorkoutSession(type: .outdoorWalk, startTime: .now.addingTimeInterval(-600), endTime: .now)
        workout.healthKitExportState = .pending
        modelContext.insert(workout)
        try modelContext.save()
        userDefaults.set(Date.now.timeIntervalSince1970, forKey: SyncStateKey.lastSyncDate.rawValue)
        mockHealthKit.errorToThrow = HealthKitError.authorizationFailed

        await #expect(throws: HealthKitError.self) {
            try await service.performIncrementalSync()
        }

        #expect(workout.healthKitExportState == .pending)
        #expect(workout.healthKitWorkoutID == nil)
        #expect(workout.deletedAt == nil)
        #expect(mockHealthKit.saveWorkoutCallCount == 0)
    }

    @Test("Reconciliation skips deleted and already exported workouts")
    func reconciliationSkipsIneligibleWorkouts() async throws {
        let (service, mockHealthKit, userDefaults, modelContext) = makeTestEnvironment()
        let deleted = WorkoutSession(type: .outdoorWalk, startTime: .now.addingTimeInterval(-600), endTime: .now)
        deleted.healthKitExportState = .pending
        deleted.deletedAt = .now
        let exported = WorkoutSession(type: .outdoorWalk, startTime: .now.addingTimeInterval(-1_200), endTime: .now)
        exported.healthKitWorkoutID = UUID()
        exported.healthKitExportState = .exported
        modelContext.insert(deleted)
        modelContext.insert(exported)
        try modelContext.save()
        userDefaults.set(Date.now.timeIntervalSince1970, forKey: SyncStateKey.lastSyncDate.rawValue)

        try await service.performIncrementalSync()

        #expect(mockHealthKit.saveWorkoutCallCount == 0)
    }

    @Test("Failed workout batches rotate fairly instead of starving newer pending exports")
    func reconciliationRotatesFailedWorkoutBatches() async throws {
        let (service, mockHealthKit, userDefaults, modelContext) = makeTestEnvironment()
        let referenceDate = Date.now
        var newestWorkout: WorkoutSession?
        for index in 0...20 {
            let timestamp = referenceDate.addingTimeInterval(Double(index))
            let workout = WorkoutSession(
                type: .outdoorWalk,
                startTime: timestamp.addingTimeInterval(-600),
                endTime: timestamp,
                healthKitExportState: .pending,
                createdAt: timestamp,
                updatedAt: timestamp
            )
            modelContext.insert(workout)
            newestWorkout = workout
        }
        try modelContext.save()
        userDefaults.set(referenceDate.timeIntervalSince1970, forKey: SyncStateKey.lastSyncDate.rawValue)
        mockHealthKit.saveWorkoutErrorToThrow = HealthKitError.queryFailed

        try await service.performIncrementalSync()
        try await service.performIncrementalSync()

        #expect(mockHealthKit.saveWorkoutCallCount == 40)
        #expect(newestWorkout?.healthKitExportFailureCount == 1)
        #expect(newestWorkout.map { mockHealthKit.saveWorkoutIdentifiers.contains($0.stableHealthKitExportIdentifier) } == true)
    }

    @Test("Cancelled reconciliation stops the batch without recording export failures")
    func reconciliationPropagatesCancellation() async throws {
        let (service, mockHealthKit, _, modelContext) = makeTestEnvironment()
        let first = WorkoutSession(
            type: .outdoorWalk,
            startTime: .now.addingTimeInterval(-1_200),
            endTime: .now.addingTimeInterval(-600),
            healthKitExportState: .pending
        )
        let second = WorkoutSession(
            type: .outdoorWalk,
            startTime: .now.addingTimeInterval(-600),
            endTime: .now,
            healthKitExportState: .pending
        )
        modelContext.insert(first)
        modelContext.insert(second)
        try modelContext.save()
        mockHealthKit.saveWorkoutErrorToThrow = CancellationError()

        await #expect(throws: CancellationError.self) {
            try await service.reconcilePendingWorkoutExports()
        }

        #expect(mockHealthKit.saveWorkoutCallCount == 1)
        #expect(first.healthKitExportFailureCount == 0)
        #expect(second.healthKitExportFailureCount == 0)
    }

    @Test("Batch upsert does not resurrect a soft-deleted daily record")
    func batchUpsertPreservesSoftDelete() async throws {
        let (service, mockHealthKit, userDefaults, modelContext) = makeTestEnvironment()
        let day = Calendar.current.startOfDay(for: .now)
        let deleted = DailyStepRecord(
            date: day,
            steps: 500,
            distance: 10,
            floorsAscended: 0,
            floorsDescended: 0,
            activeCalories: 10,
            goalSteps: 10_000,
            source: .combined,
            deletedAt: .now
        )
        modelContext.insert(deleted)
        try modelContext.save()
        mockHealthKit.dailySummariesToReturn = [DailyStepSummary(date: day, steps: 9_000, distance: 5_000, floors: 2, calories: 300, goal: 10_000)]
        userDefaults.set(Date.now.timeIntervalSince1970, forKey: SyncStateKey.lastSyncDate.rawValue)

        try await service.performIncrementalSync()

        let records = try modelContext.fetch(FetchDescriptor<DailyStepRecord>())
        #expect(records.count == 1)
        #expect(records[0].deletedAt != nil)
        #expect(records[0].steps == 500)
    }

    private func makeTestEnvironment(
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping @MainActor () -> Date = { .now }
    ) -> (
        service: HealthKitSyncService,
        mockHealthKit: MockHealthKitService,
        userDefaults: UserDefaults,
        modelContext: ModelContext
    ) {
        let mockHealthKit = MockHealthKitService()
        let persistence = PersistenceController(inMemory: true)
        let modelContext = persistence.container.mainContext
        let goalService = GoalService(persistence: persistence)
        
        let suiteName = "HealthKitSyncServiceTests.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        userDefaults.removePersistentDomain(forName: suiteName)
        
        let service = HealthKitSyncService(
            healthKitService: mockHealthKit,
            modelContext: modelContext,
            goalService: goalService,
            userDefaults: userDefaults,
            calendar: calendar,
            now: now
        )
        
        return (service, mockHealthKit, userDefaults, modelContext)
    }

    @Test("Cold-start and pull-to-refresh day counts survive DST transitions")
    func syncWindowCountsSurviveDSTTransitions() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .autoupdatingCurrent
        let referenceDates = [
            try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12))),
            try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 12)))
        ]

        for referenceDate in referenceDates {
            for (dayCount, sync) in [
                (30, { (service: HealthKitSyncService) in try await service.performColdStartSync() }),
                (7, { (service: HealthKitSyncService) in try await service.performPullToRefresh() })
            ] {
                let (service, healthKit, _, _) = makeTestEnvironment(calendar: calendar, now: { referenceDate })
                try await sync(service)
                let range = try #require(healthKit.lastFetchDailySummariesRangeArgs)
                let days = calendar.dateComponents(
                    [.day],
                    from: calendar.startOfDay(for: range.startDate),
                    to: calendar.startOfDay(for: range.endDate)
                ).day
                #expect(days == dayCount - 1)
            }
        }
    }

    @Test("Incremental sync starts one day before the last successful sync")
    func incrementalSyncOverlapsTheLastSync() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let lastSync = now.addingTimeInterval(-3 * 24 * 60 * 60)
        let (service, healthKit, userDefaults, _) = makeTestEnvironment(now: { now })
        userDefaults.set(lastSync.timeIntervalSince1970, forKey: SyncStateKey.lastSyncDate.rawValue)

        try await service.performIncrementalSync()

        let range = try #require(healthKit.lastFetchDailySummariesRangeArgs)
        #expect(range.startDate == lastSync.addingTimeInterval(-24 * 60 * 60))
        #expect(range.endDate == now)
    }

    @Test("Needs cold start sync when never synced")
    func needsColdStartSyncWhenNeverSynced() {
        let (service, _, _, _) = makeTestEnvironment()
        
        #expect(service.needsColdStartSync() == true)
    }

    @Test("Sync checks disabled setting before scheduling")
    func syncSkipsWhenDisabled() async throws {
        let (service, _, userDefaults, _) = makeTestEnvironment()
        userDefaults.set(false, forKey: AppConstants.UserDefaultsKeys.healthKitSyncEnabled)

        #expect(service.needsColdStartSync() == false)
        #expect(service.shouldPerformForegroundSync() == false)

        try await service.performColdStartSync()
        let lastSyncTimestamp = userDefaults.double(forKey: SyncStateKey.lastSyncDate.rawValue)
        #expect(lastSyncTimestamp == 0)
    }

    @Test("Sync requests HealthKit authorization before syncing")
    func syncRequestsAuthorizationBeforeSync() async throws {
        let (service, mockHealthKit, userDefaults, _) = makeTestEnvironment()
        userDefaults.set(Date.now.timeIntervalSince1970, forKey: SyncStateKey.lastSyncDate.rawValue)

        try await service.performIncrementalSync()

        #expect(mockHealthKit.authorizationRequested == true)
    }

    @Test("Sync uses historical goals when writing daily records")
    func syncUsesHistoricalGoalsForDailyRecords() async throws {
        let (service, mockHealthKit, userDefaults, modelContext) = makeTestEnvironment()
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: .now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let goal1End = calendar.date(byAdding: .second, value: -1, to: today) ?? today

        modelContext.insert(StepGoal(dailySteps: 8000, startDate: yesterday, endDate: goal1End))
        modelContext.insert(StepGoal(dailySteps: 10000, startDate: today))
        try modelContext.save()

        mockHealthKit.dailySummariesToReturn = [
            DailyStepSummary(
                date: yesterday,
                steps: 5000,
                distance: 1000,
                floors: 2,
                calories: Double(5000) * AppConstants.Metrics.caloriesPerStep,
                goal: 8000
            ),
            DailyStepSummary(
                date: today,
                steps: 7000,
                distance: 1400,
                floors: 3,
                calories: Double(7000) * AppConstants.Metrics.caloriesPerStep,
                goal: 10000
            )
        ]
        userDefaults.set(Date.now.timeIntervalSince1970, forKey: SyncStateKey.lastSyncDate.rawValue)

        try await service.performIncrementalSync()

        let descriptor = FetchDescriptor<DailyStepRecord>(
            predicate: #Predicate { $0.deletedAt == nil }
        )
        let records = try modelContext.fetch(descriptor)
        let goalsByDate = Dictionary(
            uniqueKeysWithValues: records.map { (calendar.startOfDay(for: $0.date), $0.goalSteps) }
        )

        #expect(goalsByDate[yesterday] == 8000)
        #expect(goalsByDate[today] == 10000)
    }

    @Test("Sync writes a day with a mid-day goal change using the new goal")
    func syncUsesGoalInEffectAtEndOfDay() async throws {
        let (service, mockHealthKit, userDefaults, modelContext) = makeTestEnvironment()
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.startOfDay(for: .now)
        let dayMinus2 = try #require(calendar.date(byAdding: .day, value: -2, to: today))
        let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: today))
        let changedAt = try #require(calendar.date(byAdding: .hour, value: 14, to: yesterday))

        modelContext.insert(StepGoal(dailySteps: 8000, startDate: dayMinus2, endDate: changedAt))
        modelContext.insert(StepGoal(dailySteps: 10000, startDate: changedAt))
        try modelContext.save()

        mockHealthKit.dailySummariesToReturn = [
            DailyStepSummary(
                date: dayMinus2,
                steps: 9000,
                distance: 1000,
                floors: 0,
                calories: Double(9000) * AppConstants.Metrics.caloriesPerStep,
                goal: 10000
            ),
            DailyStepSummary(
                date: yesterday,
                steps: 9000,
                distance: 1000,
                floors: 0,
                calories: Double(9000) * AppConstants.Metrics.caloriesPerStep,
                goal: 10000
            )
        ]
        userDefaults.set(Date.now.timeIntervalSince1970, forKey: SyncStateKey.lastSyncDate.rawValue)

        try await service.performIncrementalSync()

        let records = try modelContext.fetch(FetchDescriptor<DailyStepRecord>(
            predicate: #Predicate { $0.deletedAt == nil }
        ))
        let goalsByDate = Dictionary(
            uniqueKeysWithValues: records.map { (calendar.startOfDay(for: $0.date), $0.goalSteps) }
        )

        #expect(goalsByDate[dayMinus2] == 8000)
        #expect(goalsByDate[yesterday] == 10000)
    }

    @Test("Sync requests daily summaries using current activity settings")
    func syncUsesActivitySettingsForDailySummaries() async throws {
        let (service, mockHealthKit, userDefaults, _) = makeTestEnvironment()
        userDefaults.set(ActivityTrackingMode.wheelchairPushes.rawValue, forKey: AppConstants.UserDefaultsKeys.activityTrackingMode)
        userDefaults.set(DistanceEstimationMode.manual.rawValue, forKey: AppConstants.UserDefaultsKeys.distanceEstimationMode)
        userDefaults.set(0.85, forKey: AppConstants.UserDefaultsKeys.manualStepLengthMeters)
        userDefaults.set(Date.now.timeIntervalSince1970, forKey: SyncStateKey.lastSyncDate.rawValue)

        try await service.performIncrementalSync()

        let args = mockHealthKit.lastFetchDailySummariesRangeArgs
        #expect(args?.activityMode == .wheelchairPushes)
        #expect(args?.distanceMode == .manual)
        #expect(args?.manualStepLength == 0.85)
    }

    @Test("Should perform foreground sync when never synced")
    func shouldPerformForegroundSyncWhenNeverSynced() {
        let (service, _, _, _) = makeTestEnvironment()
        
        #expect(service.shouldPerformForegroundSync() == true)
    }
    
    @Test("Sync handles HealthKit errors gracefully")
    func syncHandlesHealthKitErrorsGracefully() async {
        let (service, mockHealthKit, _, _) = makeTestEnvironment()
        mockHealthKit.errorToThrow = HealthKitError.queryFailed
        
        await #expect(throws: HealthKitError.self) {
            try await service.performColdStartSync()
        }
    }

    @Test("Sync preserves historical workouts without deleting missing HealthKit IDs")
    func syncPreservesHistoricalWorkouts() async throws {
        let (service, _, _, modelContext) = makeTestEnvironment()

        // Keep this fixture older than the historical 30-day cleanup boundary.
        let oldEnd = Date.now.addingTimeInterval(-(30 * 24 * 60 * 60 + 3600))
        let ended = WorkoutSession(type: .outdoorWalk, startTime: oldEnd, endTime: oldEnd)
        let inProgress = WorkoutSession(type: .outdoorWalk, startTime: oldEnd, endTime: nil)

        modelContext.insert(ended)
        modelContext.insert(inProgress)
        try modelContext.save()

        try await service.performIncrementalSync()

        #expect(ended.deletedAt == nil)
        #expect(inProgress.deletedAt == nil)
    }

    @Test("Off-then-on toggle during suspended read retires the pre-toggle sync without writing")
    func offThenOnToggleRetiresPreToggleSync() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.mainContext
        let suiteName = "HealthKitSyncServiceTests-gen-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: AppConstants.UserDefaultsKeys.healthKitSyncEnabled)
        let priorSyncDate = Date(timeIntervalSince1970: 1_000)
        defaults.set(priorSyncDate.timeIntervalSince1970, forKey: SyncStateKey.lastSyncDate.rawValue)
        defaults.set(priorSyncDate.timeIntervalSince1970, forKey: SyncStateKey.lastColdStartDate.rawValue)
        defaults.set(2, forKey: SyncStateKey.syncVersion.rawValue)

        let today = Calendar.autoupdatingCurrent.startOfDay(for: .now)
        let history = DailyStepRecord(
            date: today, steps: 123, distance: 10, floorsAscended: 0,
            floorsDescended: 0, activeCalories: 5, goalSteps: 10_000, source: .combined
        )
        let workout = WorkoutSession(
            type: .outdoorWalk, startTime: .now.addingTimeInterval(-600),
            endTime: .now, healthKitExportState: .pending
        )
        context.insert(history)
        context.insert(workout)
        try context.save()

        let gate = HealthKitReadGate()
        let healthKit = SuspendedSummaryHealthKitService(gate: gate, date: today)
        let service = HealthKitSyncService(
            healthKitService: healthKit,
            modelContext: context,
            goalService: GoalService(persistence: persistence),
            userDefaults: defaults
        )

        let sync = Task { try await service.performPullToRefresh() }
        await gate.waitUntilSuspended()

        // Simulate SettingsView turning HealthKit Sync off and back on before the stale read returns.
        defaults.set(false, forKey: AppConstants.UserDefaultsKeys.healthKitSyncEnabled)
        service.invalidatePendingSyncs()
        defaults.set(true, forKey: AppConstants.UserDefaultsKeys.healthKitSyncEnabled)
        service.invalidatePendingSyncs()

        gate.release()
        try await sync.value

        #expect(history.steps == 123)
        #expect(workout.healthKitExportState == .pending)
        #expect(workout.healthKitWorkoutID == nil)
        #expect(healthKit.saveWorkoutCallCount == 0)
        #expect(defaults.double(forKey: SyncStateKey.lastSyncDate.rawValue) == priorSyncDate.timeIntervalSince1970)
        #expect(defaults.double(forKey: SyncStateKey.lastColdStartDate.rawValue) == priorSyncDate.timeIntervalSince1970)
    }

    @Test("Queued caller cancelled while predecessor is suspended never executes its operation")
    func queuedCancellationSkipsOperationAfterPredecessorCompletes() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.mainContext
        let suiteName = "HealthKitSyncServiceTests-cancel-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: AppConstants.UserDefaultsKeys.healthKitSyncEnabled)

        let today = Calendar.autoupdatingCurrent.startOfDay(for: .now)
        let gate = HealthKitReadGate()
        let healthKit = SuspendedSummaryHealthKitService(gate: gate, date: today)
        let service = HealthKitSyncService(
            healthKitService: healthKit,
            modelContext: context,
            goalService: GoalService(persistence: persistence),
            userDefaults: defaults
        )
        let secondQueued = SyncTestSignal()
        var entered = 0
        service.onEnterSerialized = {
            entered += 1
            if entered == 2 {
                secondQueued.signal()
            }
        }

        let first = Task { try await service.performPullToRefresh() }
        await gate.waitUntilSuspended()
        let second = Task { try await service.performPullToRefresh() }
        await secondQueued.wait()
        second.cancel()
        gate.release()

        try await first.value
        await #expect(throws: CancellationError.self) {
            try await second.value
        }
        #expect(healthKit.fetchCallCount == 1)
    }

    @Test("Concurrent serialized syncs with toggles and pending exports never overlap or duplicate rows")
    func randomizedConcurrentSyncsStaySerialized() async throws {
        for seed: UInt64 in 1...8 {
            var rng = SeededGenerator(seed: seed)
            let persistence = PersistenceController(inMemory: true)
            let context = persistence.container.mainContext
            let suiteName = "HealthKitSyncServiceTests-prop-\(seed)-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }
            defaults.set(true, forKey: AppConstants.UserDefaultsKeys.healthKitSyncEnabled)

            let today = Calendar.autoupdatingCurrent.startOfDay(for: .now)
            let deletedDay = Calendar.autoupdatingCurrent.date(byAdding: .day, value: -1, to: today) ?? today
            context.insert(DailyStepRecord(
                date: deletedDay, steps: 222, distance: 10, floorsAscended: 0,
                floorsDescended: 0, activeCalories: 5, goalSteps: 10_000, source: .combined,
                deletedAt: .now
            ))
            let workout = WorkoutSession(
                type: .outdoorWalk, startTime: .now.addingTimeInterval(-600),
                endTime: .now, healthKitExportState: .pending
            )
            context.insert(workout)
            try context.save()

            let probe = SerializedProbeHealthKitService(dates: [today, deletedDay])
            let service = HealthKitSyncService(
                healthKitService: probe,
                modelContext: context,
                goalService: GoalService(persistence: persistence),
                userDefaults: defaults
            )
            let allQueued = SyncTestSignal()
            let opCount = 5
            var queuedCount = 0
            service.onEnterSerialized = {
                queuedCount += 1
                if queuedCount == opCount {
                    allQueued.signal()
                }
            }

            // Hold the first daily sync inside fetchDailySummaries before queuing overlapping calls or toggling off.
            let firstTask = Task { @MainActor in
                try await service.performColdStartSync()
            }
            await probe.waitUntilFirstFetchEntered()

            let remainingOps = (0..<(opCount - 1)).map { _ in rng.nextInt(in: 0...3) }
            let toggleOff = rng.nextBool(probability: 0.4)
            let remainingTasks = remainingOps.map { op in
                Task { @MainActor in
                    if toggleOff && op == 2 {
                        defaults.set(false, forKey: AppConstants.UserDefaultsKeys.healthKitSyncEnabled)
                        service.invalidatePendingSyncs()
                    }
                    switch op {
                    case 0: try await service.performColdStartSync()
                    case 1: try await service.performIncrementalSync()
                    case 2: try await service.performPullToRefresh()
                    default: try await service.reconcilePendingWorkoutExports()
                    }
                }
            }
            await allQueued.wait()
            probe.releaseFirstFetch()
            try await firstTask.value
            for task in remainingTasks {
                try await task.value
            }

            #expect(queuedCount == opCount)
            #expect(probe.fetchCallCount > 0)
            #expect(probe.maxConcurrent == 1)
            #expect(probe.maxConcurrentExports <= 1)
            let rows = try context.fetch(FetchDescriptor<DailyStepRecord>())
            let days = rows.map { Calendar.autoupdatingCurrent.startOfDay(for: $0.date) }
            #expect(Set(days).count == days.count)
            let preservedDelete = rows.first { Calendar.autoupdatingCurrent.isDate($0.date, inSameDayAs: deletedDay) }
            #expect(preservedDelete?.deletedAt != nil)
            #expect(preservedDelete?.steps == 222)
        }
    }
}

@MainActor
private final class SyncTestSignal {
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        guard !signaled else { return }
        signaled = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }

    func wait() async {
        if signaled { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}

@MainActor
private final class SerializedProbeHealthKitService: HealthKitServiceProtocol {
    private let dates: [Date]
    private var inFlight = 0
    private var exportsInFlight = 0
    private var heldFirst = false
    private var firstFetchContinuation: CheckedContinuation<Void, Never>?
    private let firstFetchEntered = SyncTestSignal()
    private var released = false
    private(set) var fetchCallCount = 0
    private(set) var maxConcurrent = 0
    private(set) var maxConcurrentExports = 0

    init(dates: [Date]) {
        self.dates = dates
    }

    func waitUntilFirstFetchEntered() async {
        await firstFetchEntered.wait()
    }

    func releaseFirstFetch() {
        released = true
        firstFetchContinuation?.resume()
        firstFetchContinuation = nil
    }

    func requestAuthorization() async throws {}
    func fetchTodaySteps() async throws -> Int { 0 }
    func fetchSteps(from startDate: Date, to endDate: Date) async throws -> Int { 0 }
    func fetchWheelchairPushes(from startDate: Date, to endDate: Date) async throws -> Int { 0 }
    func fetchDistance(from startDate: Date, to endDate: Date) async throws -> Double { 0 }
    func fetchWheelchairDistance(from startDate: Date, to endDate: Date) async throws -> Double { 0 }
    func fetchFloors(from startDate: Date, to endDate: Date) async throws -> Int { 0 }
    func fetchLatestHeartRateSample(from startDate: Date, to endDate: Date) async throws -> HeartRateSample? { nil }
    func fetchDailySummaries(
        days: Int, activityMode: ActivityTrackingMode, distanceMode: DistanceEstimationMode,
        manualStepLength: Double, dailyGoal: Int
    ) async throws -> [DailyStepSummary] { [] }
    func fetchDailySummaries(
        from startDate: Date, to endDate: Date, activityMode: ActivityTrackingMode,
        distanceMode: DistanceEstimationMode, manualStepLength: Double, dailyGoal: Int
    ) async throws -> [DailyStepSummary] {
        fetchCallCount += 1
        inFlight += 1
        maxConcurrent = max(maxConcurrent, inFlight)
        defer { inFlight -= 1 }
        if !heldFirst && !released {
            heldFirst = true
            firstFetchEntered.signal()
            await withCheckedContinuation { continuation in
                firstFetchContinuation = continuation
            }
        }
        return dates.map { DailyStepSummary(date: $0, steps: 4_000, distance: 2_500, floors: 2, calories: 160, goal: dailyGoal) }
    }
    func saveWorkout(_ session: WorkoutSession) async throws -> HealthKitWorkoutSaveOutcome {
        exportsInFlight += 1
        maxConcurrentExports = max(maxConcurrentExports, exportsInFlight)
        defer { exportsInFlight -= 1 }
        await Task.yield()
        return .exported(UUID())
    }
}

@MainActor
private final class SuspendedSummaryHealthKitService: HealthKitServiceProtocol {
    private let gate: HealthKitReadGate
    private let date: Date
    private(set) var fetchCallCount = 0
    private(set) var saveWorkoutCallCount = 0

    init(gate: HealthKitReadGate, date: Date) {
        self.gate = gate
        self.date = date
    }

    func requestAuthorization() async throws {}
    func fetchTodaySteps() async throws -> Int { 0 }
    func fetchSteps(from startDate: Date, to endDate: Date) async throws -> Int { 0 }
    func fetchWheelchairPushes(from startDate: Date, to endDate: Date) async throws -> Int { 0 }
    func fetchDistance(from startDate: Date, to endDate: Date) async throws -> Double { 0 }
    func fetchWheelchairDistance(from startDate: Date, to endDate: Date) async throws -> Double { 0 }
    func fetchFloors(from startDate: Date, to endDate: Date) async throws -> Int { 0 }
    func fetchLatestHeartRateSample(from startDate: Date, to endDate: Date) async throws -> HeartRateSample? { nil }
    func fetchDailySummaries(
        days: Int, activityMode: ActivityTrackingMode, distanceMode: DistanceEstimationMode,
        manualStepLength: Double, dailyGoal: Int
    ) async throws -> [DailyStepSummary] { [] }
    func fetchDailySummaries(
        from startDate: Date, to endDate: Date, activityMode: ActivityTrackingMode,
        distanceMode: DistanceEstimationMode, manualStepLength: Double, dailyGoal: Int
    ) async throws -> [DailyStepSummary] {
        fetchCallCount += 1
        await gate.suspend()
        return [DailyStepSummary(date: date, steps: 9_999, distance: 100, floors: 1, calories: 20, goal: dailyGoal)]
    }
    func saveWorkout(_ session: WorkoutSession) async throws -> HealthKitWorkoutSaveOutcome {
        saveWorkoutCallCount += 1
        return .exported(UUID())
    }
}

// MARK: - AIContextSnapshot Model Tests

@Suite("AIContextSnapshot Model Tests")
struct AIContextSnapshotModelTests {
    
    @Test("Snapshot can be persisted to SwiftData")
    @MainActor
    func snapshotCanBePersistedToSwiftData() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.mainContext
        
        let snapshot = AIContextSnapshot(
            last7DaysSteps: [5000, 6000, 7000, 8000, 9000, 10000, 11000],
            last7DaysAverage: 8000,
            currentStreak: 7
        )
        
        context.insert(snapshot)
        try context.save()
        
        let descriptor = FetchDescriptor<AIContextSnapshot>()
        let fetched = try context.fetch(descriptor)
        
        #expect(fetched.count == 1)
        #expect(fetched.first?.last7DaysSteps == [5000, 6000, 7000, 8000, 9000, 10000, 11000])
        #expect(fetched.first?.last7DaysAverage == 8000)
        #expect(fetched.first?.currentStreak == 7)
    }
    
}

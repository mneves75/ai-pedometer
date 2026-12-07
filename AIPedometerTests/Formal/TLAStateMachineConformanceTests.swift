import Foundation
import SwiftData
import Testing

@testable import AIPedometer

@Suite("TLA+ Trace Conformance Tests", .serialized)
@MainActor
struct TLAStateMachineConformanceTests {
    @Test("WorkoutSessionController emits trace conforming to WorkoutLifecycle.tla")
    func workoutControllerConformsToTLA() async {
        let persistence = PersistenceController(inMemory: true)
        let metricsSource = ConformanceMetricsSource()
        metricsSource.snapshotToReturn = PedometerSnapshot(steps: 100, distance: 80, floorsAscended: 1)
        let liveActivity = ConformanceLiveActivityManager()
        var currentDate = Date(timeIntervalSince1970: 10_000)

        let controller = WorkoutSessionController(
            modelContext: persistence.container.mainContext,
            healthKitService: MockHealthKitService(),
            metricsSource: metricsSource,
            liveActivityManager: liveActivity,
            now: { currentDate }
        )

        var trace: [FormalTraceObservation] = []
        controller.formalTraceObserver = { observation in
            trace.append(observation)
        }
        controller.emitFormalTrace(action: nil)

        let startTask = Task { await controller.startWorkout(type: .outdoorWalk, targetSteps: nil) }
        await liveActivity.waitUntilOrphanCleanupEntered()
        liveActivity.finishOrphanCleanup()
        await startTask.value

        controller.pauseWorkout()
        currentDate = currentDate.addingTimeInterval(25)
        controller.resumeWorkout()
        await controller.finishWorkout()

        // Start a second session to exercise ResetCompleted (.completed -> .idle) -> StartWorkoutEnter.
        currentDate = currentDate.addingTimeInterval(5)
        await controller.startWorkout(type: .outdoorWalk, targetSteps: nil)
        await controller.discardWorkout()

        #expect(!trace.isEmpty)
        Self.emitTraceLines(spec: "WorkoutLifecycle", trace: trace)
    }

    @Test("StepTrackingService emits trace conforming to StepTrackingRefresh.tla")
    func stepTrackingConformsToTLA() async {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }
        let calendar = Calendar(identifier: .gregorian)
        var currentNow = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 23, minute: 58, second: 0))!
        let healthKit = MockHealthKitService()
        healthKit.stepsToReturn = 100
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

        // Establish post-initial-refresh Day 1 baseline state matching StepTrackingRefresh.Init.
        await service.start()
        var trace: [FormalTraceObservation] = []
        service.formalTraceObserver = { observation in
            trace.append(observation)
        }
        service.emitStepTrackingFormalTrace(
            action: nil,
            capturedStartOfDay: calendar.startOfDay(for: currentNow),
            refreshInFlight: false
        )

        let fetchEntered = ConformanceLatch()
        let releaseFetch = ConformanceLatch()
        healthKit.fetchStepsHandler = { _, _ in
            fetchEntered.signal()
            await releaseFetch.wait()
            return 100
        }

        let refreshTask = Task { await service.refreshTodayData() }
        await fetchEntered.wait()

        // Midnight rollover arrives via live motion update before stale HealthKit fetch resumes.
        currentNow = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 0, minute: 0, second: 5))!
        motion.liveUpdateHandler?(PedometerSnapshot(steps: 0, distance: 0, floorsAscended: 0))
        releaseFetch.signal()
        await refreshTask.value

        #expect(service.todaySteps == 0)

        // Switch to wheelchair mode and verify live baseline clears cleanly.
        testDefaults.defaults.set(
            ActivityTrackingMode.wheelchairPushes.rawValue,
            forKey: AppConstants.UserDefaultsKeys.activityTrackingMode
        )
        await service.applySettingsChange()

        #expect(!trace.isEmpty)
        Self.emitTraceLines(spec: "StepTrackingRefresh", trace: trace)
    }

    @Test("TipJarStore emits trace conforming to TipJarPurchase.tla")
    func tipJarConformsToTLA() async throws {
        let suiteName = "TipJarConformance.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: "TipJarStore.pendingPurchase")
        defaults.set("attempting", forKey: "TipJarStore.pendingPurchasePhase")

        let driver = ConformanceTipJarDriver()
        var handledCount = 0
        let store = TipJarStore(
            driver: driver,
            maxRetryAttempts: 1,
            initialRetryDelay: .nanoseconds(1),
            pendingPurchaseDefaults: defaults,
            onTransactionEventHandled: { _ in handledCount += 1 }
        )

        var trace: [FormalTraceObservation] = []
        store.formalTraceObserver = { observation in
            trace.append(observation)
        }
        store.emitTipJarFormalTrace(action: nil)

        let loadTask = Task { await store.loadProduct() }
        await driver.waitUntilReconcileCheckEntered()
        await driver.yield(.tipDelivered(transactionID: "tx-conform-1"))
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while handledCount == 0 && clock.now < deadline {
            await Task.yield()
        }
        await driver.resumeReconcile(hasUnfinished: false)
        await loadTask.value

        #expect(store.purchaseState == .success)
        Self.emitTraceLines(spec: "TipJarPurchase", trace: trace)
    }

    private static func emitTraceLines(spec: String, trace: [FormalTraceObservation]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let lines = trace.compactMap { observation -> String? in
            guard let data = try? encoder.encode(observation),
                  let json = String(data: data, encoding: .utf8) else { return nil }
            return json
        }

        if ProcessInfo.processInfo.environment["AIPEDOMETER_EMIT_TLA_TRACES"] == "1" {
            for line in lines {
                print("TLA_TRACE|\(spec)|\(line)")
            }
        }

        if let dir = ProcessInfo.processInfo.environment["AIPEDOMETER_CONFORM_TRACE_DIR"], !dir.isEmpty {
            let dirURL = URL(fileURLWithPath: dir, isDirectory: true)
            try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            let fileURL = dirURL.appendingPathComponent("\(spec).jsonl")
            let body = lines.joined(separator: "\n") + "\n"
            try? body.write(to: fileURL, atomically: true, encoding: .utf8)
        }
    }
}

@MainActor
private final class ConformanceMetricsSource: WorkoutLiveMetricsSource {
    var snapshotToReturn = PedometerSnapshot(steps: 0, distance: 0, floorsAscended: 0)
    func start(from _: Date) throws {}
    func stop() {}
    func currentSnapshot() -> PedometerSnapshot? { snapshotToReturn }
    func snapshot() async throws -> PedometerSnapshot { snapshotToReturn }
}

@MainActor
private final class ConformanceLiveActivityManager: LiveActivityManaging {
    private var cleanupEntered = false
    private var enteredContinuation: CheckedContinuation<Void, Never>?
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    func endOrphanedActivities() async {
        cleanupEntered = true
        enteredContinuation?.resume()
        enteredContinuation = nil
        await withCheckedContinuation { releaseContinuation = $0 }
    }

    func waitUntilOrphanCleanupEntered() async {
        if cleanupEntered { return }
        await withCheckedContinuation { enteredContinuation = $0 }
    }

    func finishOrphanCleanup() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }

    func start(type _: WorkoutType) {}
    func update(steps _: Int, distance _: Double, calories _: Double) async {}
    func end(discarded _: Bool) async {}
}

private actor ConformanceTipJarDriver: TipJarDriver {
    nonisolated let canMakePayments = true
    private var continuation: AsyncStream<TipJarTransactionEvent>.Continuation?
    private var reconcileEnteredContinuation: CheckedContinuation<Void, Never>?
    private var reconcileGate: CheckedContinuation<Bool, Never>?
    private var entered = false

    func loadProduct() async throws -> TipJarStore.TipJarProduct? {
        TipJarStore.TipJarProduct(id: AppConstants.TipJar.productID, displayPrice: "$1.99")
    }

    func purchase() async throws -> TipJarPurchaseOutcome { .cancelled }
    func finish(transactionID _: String) async {}

    func hasVerifiedUnfinishedTransaction(productID _: String) async -> Bool {
        entered = true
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
        if entered { return }
        await withCheckedContinuation { reconcileEnteredContinuation = $0 }
    }

    func resumeReconcile(hasUnfinished: Bool) {
        reconcileGate?.resume(returning: hasUnfinished)
        reconcileGate = nil
    }
}

@MainActor
private final class ConformanceLatch {
    private var signaled = false
    func signal() { signaled = true }
    func wait() async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !signaled && clock.now < deadline {
            await Task.yield()
        }
    }
}

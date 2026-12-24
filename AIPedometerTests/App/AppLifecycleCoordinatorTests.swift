import SwiftUI
import Testing

@testable import AIPedometer

@MainActor
private final class LifecycleRecorder {
    var healthAuth = 0
    var motionAuth = 0
    var aiAvailability = 0
    var coachSession = 0
    var insightCache = 0
    var today = 0
    var streak = 0
    var foreground = 0
    var sharedDataFlushes = 0
    var startupComplete = true
    var duringHealthAuth: @MainActor () async -> Void = {}
    var duringTodayRefresh: @MainActor () -> Void = {}

    /// Every refresh an active transition performs, in call order.
    var counts: [Int] {
        [healthAuth, motionAuth, aiAvailability, coachSession, insightCache, today, streak, foreground]
    }

    func makeCoordinator(
        isTesting: Bool = false,
        onboardingCompleted: Bool = true,
        skipDataRefreshOnInitialActive: Bool = false
    ) -> AppLifecycleCoordinator {
        AppLifecycleCoordinator(
            isTesting: { isTesting },
            isOnboardingCompleted: { onboardingCompleted },
            isStartupComplete: { self.startupComplete },
            refreshHealthAuthorization: {
                self.healthAuth += 1
                await self.duringHealthAuth()
            },
            refreshMotionAuthorization: { self.motionAuth += 1 },
            refreshAIAvailability: { self.aiAvailability += 1 },
            refreshCoachSession: { self.coachSession += 1 },
            clearInsightCacheIfNeeded: { self.insightCache += 1 },
            refreshTodayData: {
                self.today += 1
                self.duringTodayRefresh()
            },
            refreshStreak: { self.streak += 1 },
            performForegroundRefresh: { self.foreground += 1 },
            flushSharedData: { self.sharedDataFlushes += 1 },
            skipDataRefreshOnInitialActive: skipDataRefreshOnInitialActive
        )
    }
}

private let noRefresh = [0, 0, 0, 0, 0, 0, 0, 0]
private let oneRefresh = [1, 1, 1, 1, 1, 1, 1, 1]

@MainActor
struct AppLifecycleCoordinatorTests {
    @Test("Active scene phase triggers refresh work once per transition")
    func activePhaseTriggersRefreshOncePerTransition() async {
        let recorder = LifecycleRecorder()
        let coordinator = recorder.makeCoordinator()

        await coordinator.handle(scenePhase: .active)

        #expect(recorder.counts == oneRefresh)

        await coordinator.handle(scenePhase: .active)

        #expect(recorder.counts == oneRefresh)

        await coordinator.handle(scenePhase: .inactive)
        await coordinator.handle(scenePhase: .active)

        #expect(recorder.counts == oneRefresh.map { $0 * 2 })
    }

    @Test("Lifecycle refreshes skip when onboarding is incomplete")
    func lifecycleSkipsWhenOnboardingIncomplete() async {
        let recorder = LifecycleRecorder()
        let coordinator = recorder.makeCoordinator(onboardingCompleted: false)

        await coordinator.handle(scenePhase: .active)

        #expect(recorder.counts == noRefresh)
    }

    @Test("Lifecycle refreshes skip during UI testing")
    func lifecycleSkipsDuringUITesting() async {
        let recorder = LifecycleRecorder()
        let coordinator = recorder.makeCoordinator(isTesting: true)

        await coordinator.handle(scenePhase: .active)

        #expect(recorder.counts == noRefresh)
    }

    @Test("Lifecycle refreshes skip until startup is complete")
    func lifecycleSkipsUntilStartupCompletes() async {
        let recorder = LifecycleRecorder()
        recorder.startupComplete = false
        let coordinator = recorder.makeCoordinator()

        await coordinator.handle(scenePhase: .active)

        #expect(recorder.counts == noRefresh)
    }

    @Test("Cold-launch .active is retried explicitly when startup completes")
    func coldLaunchActiveRecoversOnceStartupCompletes() async {
        // SwiftUI fires `.active` immediately on cold launch but does not emit it again merely
        // because startup completed. The post-startup entry point must own that retry.
        let recorder = LifecycleRecorder()
        recorder.startupComplete = false
        let coordinator = recorder.makeCoordinator()

        await coordinator.handle(scenePhase: .active)
        #expect(recorder.counts == noRefresh)

        recorder.startupComplete = true
        await coordinator.handleStartupCompletion(scenePhase: .active)
        #expect(recorder.counts == oneRefresh)
    }

    @Test("Startup completion does not replace a newer background phase")
    func startupCompletionPreservesNewerBackgroundPhase() async {
        let recorder = LifecycleRecorder()
        recorder.startupComplete = false
        let coordinator = recorder.makeCoordinator()

        await coordinator.handle(scenePhase: .active)
        await coordinator.handle(scenePhase: .background)
        recorder.startupComplete = true

        // The completion callback may still hold the phase captured before its await.
        await coordinator.handleStartupCompletion(scenePhase: .active)

        #expect(recorder.counts == noRefresh)
    }

    @Test("Startup completion retries a newer active phase")
    func startupCompletionRetriesNewerActivePhase() async {
        let recorder = LifecycleRecorder()
        recorder.startupComplete = false
        let coordinator = recorder.makeCoordinator()

        await coordinator.handle(scenePhase: .inactive)
        await coordinator.handle(scenePhase: .active)
        recorder.startupComplete = true

        // The completion callback may still hold the phase captured before its await.
        await coordinator.handleStartupCompletion(scenePhase: .inactive)

        #expect(recorder.counts == oneRefresh)
    }

    @Test("Startup completion seeds the initial phase when no transition was observed")
    func startupCompletionSeedsInitialPhase() async {
        let recorder = LifecycleRecorder()
        let coordinator = recorder.makeCoordinator()

        await coordinator.handleStartupCompletion(scenePhase: .active)

        #expect(recorder.counts == oneRefresh)
    }

    @Test("Post-startup retry does not duplicate active work already in flight")
    func postStartupRetryDoesNotDuplicateActiveWork() async {
        let activeRefreshStarted = AppLifecycleTestLatch()
        let releaseActiveRefresh = AppLifecycleTestLatch()
        let startupRetryStarted = AppLifecycleTestLatch()

        let recorder = LifecycleRecorder()
        recorder.duringHealthAuth = {
            activeRefreshStarted.signal()
            await releaseActiveRefresh.wait()
        }
        let coordinator = recorder.makeCoordinator()

        let sceneTransition = Task { @MainActor in
            await coordinator.handle(scenePhase: .active)
        }
        await activeRefreshStarted.wait()

        let startupCompletion = Task { @MainActor in
            startupRetryStarted.signal()
            await coordinator.handleStartupCompletion(scenePhase: .active)
        }
        await startupRetryStarted.wait()

        #expect(recorder.healthAuth == 1)
        releaseActiveRefresh.signal()

        await sceneTransition.value
        await startupCompletion.value

        #expect(recorder.healthAuth == 1)
        #expect(recorder.foreground == 1)
    }

    @Test("Cancelling a duplicate waiter preserves the owning active refresh")
    func cancellingDuplicateWaiterPreservesActiveRefresh() async {
        let activeRefreshStarted = AppLifecycleTestLatch()
        let releaseActiveRefresh = AppLifecycleTestLatch()
        let duplicateStarted = AppLifecycleTestLatch()

        let recorder = LifecycleRecorder()
        recorder.duringHealthAuth = {
            activeRefreshStarted.signal()
            await releaseActiveRefresh.wait()
        }
        let coordinator = recorder.makeCoordinator()

        let owner = Task { await coordinator.handle(scenePhase: .active) }
        await activeRefreshStarted.wait()
        let duplicate = Task {
            duplicateStarted.signal()
            await coordinator.handleStartupCompletion(scenePhase: .active)
        }
        await duplicateStarted.wait()
        duplicate.cancel()
        releaseActiveRefresh.signal()
        await owner.value
        await duplicate.value

        #expect(recorder.foreground == 1)
    }

    @Test("Background and reactivation invalidate stale active refresh without losing the latest")
    func backgroundTransitionInvalidatesInFlightActiveRefresh() async {
        let activeRefreshStarted = AppLifecycleTestLatch()
        let releaseActiveRefresh = AppLifecycleTestLatch()
        let backgroundTransitionStarted = AppLifecycleTestLatch()
        let latestActiveTransitionStarted = AppLifecycleTestLatch()

        let recorder = LifecycleRecorder()
        recorder.duringHealthAuth = {
            activeRefreshStarted.signal()
            await releaseActiveRefresh.waitIgnoringCancellation()
        }
        let coordinator = recorder.makeCoordinator()

        let staleActiveRefresh = Task { @MainActor in
            await coordinator.handle(scenePhase: .active)
        }
        await activeRefreshStarted.wait()

        let backgroundTransition = Task { @MainActor in
            backgroundTransitionStarted.signal()
            await coordinator.handle(scenePhase: .background)
        }
        await backgroundTransitionStarted.wait()

        let latestActiveTransition = Task { @MainActor in
            latestActiveTransitionStarted.signal()
            await coordinator.handle(scenePhase: .active)
        }
        await latestActiveTransitionStarted.wait()

        #expect(recorder.sharedDataFlushes == 1)
        #expect(recorder.today == 0)
        #expect(recorder.foreground == 0)

        releaseActiveRefresh.signal()
        await staleActiveRefresh.value
        await backgroundTransition.value
        await latestActiveTransition.value

        #expect(recorder.healthAuth == 2)
        #expect(recorder.today == 1)
        #expect(recorder.foreground == 1)
    }

    @Test("Cancelled active refresh is retried on the next active call")
    func cancelledActiveRefreshRetries() async {
        var cancelTask: (() -> Void)?

        let recorder = LifecycleRecorder()
        recorder.duringTodayRefresh = { cancelTask?() }
        let coordinator = recorder.makeCoordinator()

        let firstAttempt = Task { @MainActor in
            await coordinator.handle(scenePhase: .active)
        }
        cancelTask = { firstAttempt.cancel() }
        await firstAttempt.value

        #expect(recorder.healthAuth == 1)
        #expect(recorder.today == 1)
        #expect(recorder.foreground == 0)

        cancelTask = nil
        await coordinator.handle(scenePhase: .active)

        #expect(recorder.healthAuth == 2)
        #expect(recorder.today == 2)
        #expect(recorder.foreground == 1)
    }

    @Test("Backgrounding during startup ensures first active return runs full refresh")
    func backgroundDuringStartupRefreshesOnFirstActiveReturn() async {
        let recorder = LifecycleRecorder()
        recorder.startupComplete = false
        let coordinator = recorder.makeCoordinator(skipDataRefreshOnInitialActive: true)

        await coordinator.handle(scenePhase: .active)
        await coordinator.handle(scenePhase: .background)
        recorder.startupComplete = true
        await coordinator.handleStartupCompletion(scenePhase: .active)

        #expect(recorder.counts == noRefresh)

        await coordinator.handle(scenePhase: .active)

        #expect(recorder.healthAuth == 1)
        #expect(recorder.today == 1)
        #expect(recorder.streak == 1)
        #expect(recorder.foreground == 1)
    }

    @Test("Startup completion while inactive refreshes on next active transition")
    func inactiveAtStartupCompletionRefreshesOnNextActiveReturn() async {
        let recorder = LifecycleRecorder()
        recorder.startupComplete = false
        let coordinator = recorder.makeCoordinator(skipDataRefreshOnInitialActive: true)

        await coordinator.handle(scenePhase: .inactive)
        recorder.startupComplete = true
        await coordinator.handleStartupCompletion(scenePhase: .inactive)

        #expect(recorder.counts == noRefresh)

        await coordinator.handle(scenePhase: .active)

        #expect(recorder.healthAuth == 1)
        #expect(recorder.today == 1)
        #expect(recorder.streak == 1)
        #expect(recorder.foreground == 1)
    }
}

@MainActor
private final class AppLifecycleTestLatch {
    private var isSignaled = false

    func wait(timeout: Duration = .seconds(5)) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)

        while !isSignaled {
            if Task.isCancelled { return }
            guard clock.now < deadline else {
                Issue.record("Timed out waiting for an app-lifecycle test rendezvous")
                signal()
                return
            }
            await Task.yield()
        }
    }

    func waitIgnoringCancellation(timeout: Duration = .seconds(5)) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)

        while !isSignaled {
            guard clock.now < deadline else {
                Issue.record("Timed out waiting for an app-lifecycle test rendezvous")
                signal()
                return
            }
            await Task.yield()
        }
    }

    func signal() {
        guard !isSignaled else { return }
        isSignaled = true
    }
}

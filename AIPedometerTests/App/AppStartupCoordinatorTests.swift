import Testing

@testable import AIPedometer

@MainActor
private final class StartupCounter {
    var healthRefresh = 0
    var motionRefresh = 0
    var scheduleRefresh = 0
    var watchStart = 0
    var stepTrackingStart = 0
    var initialSync = 0

    var counts: [Int] {
        [healthRefresh, motionRefresh, scheduleRefresh, watchStart, stepTrackingStart, initialSync]
    }

    func makeCoordinator(
        isTesting: Bool = false,
        duringMotionRefresh: @escaping @MainActor () -> Void = {},
        duringInitialSync: @escaping @MainActor () -> Void = {}
    ) -> AppStartupCoordinator {
        AppStartupCoordinator(
            isTesting: { isTesting },
            refreshHealthAuthorization: { self.healthRefresh += 1 },
            refreshMotionAuthorization: {
                self.motionRefresh += 1
                duringMotionRefresh()
            },
            scheduleAppRefresh: { self.scheduleRefresh += 1 },
            startWatchSync: { self.watchStart += 1 },
            startStepTracking: { self.stepTrackingStart += 1 },
            performInitialSync: {
                self.initialSync += 1
                duringInitialSync()
            }
        )
    }
}

@Suite("AppStartupCoordinator")
@MainActor
struct AppStartupCoordinatorTests {
    @Test("Does not start when onboarding is incomplete")
    func doesNotStartWhenOnboardingIncomplete() async {
        let counter = StartupCounter()
        let coordinator = counter.makeCoordinator()

        await coordinator.startIfNeeded(onboardingCompleted: false)

        #expect(counter.counts == [0, 0, 0, 0, 0, 0])
    }

    @Test("Does not start during UI testing")
    func doesNotStartDuringUITesting() async {
        let counter = StartupCounter()
        let coordinator = counter.makeCoordinator(isTesting: true)

        await coordinator.startIfNeeded(onboardingCompleted: true)

        #expect(counter.counts == [0, 0, 0, 0, 0, 0])
    }

    @Test("Starts only once after onboarding completes")
    func startsOnlyOnce() async {
        let counter = StartupCounter()
        let coordinator = counter.makeCoordinator()

        await coordinator.startIfNeeded(onboardingCompleted: true)
        await coordinator.startIfNeeded(onboardingCompleted: true)

        #expect(counter.counts == [1, 1, 1, 1, 1, 1])
        #expect(coordinator.hasCompletedStartup)
    }

    @Test("Cancelled startup retries on next invocation (2026-05-19 regression)")
    func cancelledStartupRetriesOnNextInvocation() async {
        // Repro for finding-startup-cancellation: if the calling Task is cancelled mid-flight,
        // `didStart` previously latched at `true` while `hasCompletedStartup` stayed false,
        // leaving the app permanently half-initialized. The fix resets `didStart` when the
        // task ends with `Task.isCancelled == true`.
        let counter = StartupCounter()

        // First closure that fires during startup will cancel the surrounding Task,
        // simulating SwiftUI tearing down the `.task` modifier mid-startup.
        var cancelTask: (() -> Void)?
        let coordinator = counter.makeCoordinator(duringMotionRefresh: { cancelTask?() })

        let firstAttempt = Task { @MainActor in
            await coordinator.startIfNeeded(onboardingCompleted: true)
        }
        cancelTask = { firstAttempt.cancel() }
        await firstAttempt.value

        #expect(coordinator.hasCompletedStartup == false)

        // Wipe the cancel hook so the retry actually finishes.
        cancelTask = nil
        await coordinator.startIfNeeded(onboardingCompleted: true)

        #expect(coordinator.hasCompletedStartup)
        // Cancellation stops before later side effects, so retrying does not double-register
        // background/watch/workout work from a half-cancelled first pass.
        #expect(counter.healthRefresh == 2)
        #expect(counter.motionRefresh == 2)
        #expect(counter.scheduleRefresh == 1)
        #expect(counter.watchStart == 1)
        #expect(counter.stepTrackingStart == 1)
        #expect(counter.initialSync == 1)
    }

    @Test("Late cancellation after final startup step does not re-run side effects")
    func lateCancellationDoesNotRerunCompletedStartup() async {
        // Once `performInitialSync` has returned, startup side effects have all run. A SwiftUI
        // task cancellation arriving at that point should not reset `didStart` and restart
        // background/watch/pedometer work on the next attachment.
        let counter = StartupCounter()
        var cancelTask: (() -> Void)?
        let coordinator = counter.makeCoordinator(duringInitialSync: { cancelTask?() })

        let firstAttempt = Task { @MainActor in
            await coordinator.startIfNeeded(onboardingCompleted: true)
        }
        cancelTask = { firstAttempt.cancel() }
        await firstAttempt.value

        #expect(coordinator.hasCompletedStartup)

        cancelTask = nil
        await coordinator.startIfNeeded(onboardingCompleted: true)

        #expect(counter.counts == [1, 1, 1, 1, 1, 1])
    }
}

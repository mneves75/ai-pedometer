import Foundation

/// Binds the step-tracking service to the startup and lifecycle coordinators.
///
/// `AIPedometerApp` and the launch-path tests build the coordinators through this one factory,
/// so a test drives the same cold-start and resume wiring the app ships.
@MainActor
enum AppLaunchWiring {
    struct Coordinators {
        let startup: AppStartupCoordinator
        let lifecycle: AppLifecycleCoordinator
    }

    static func makeCoordinators(
        trackingService: StepTrackingService,
        isTesting: @escaping () -> Bool,
        isOnboardingCompleted: @escaping () -> Bool,
        refreshHealthAuthorization: @escaping () async -> Void,
        refreshMotionAuthorization: @escaping () -> Void,
        scheduleAppRefresh: @escaping () -> Void,
        startWatchSync: @escaping () -> Void,
        performAutomaticSync: @escaping () async throws -> Bool,
        refreshAIAvailability: @escaping () -> Void,
        refreshCoachSession: @escaping () -> Void,
        clearInsightCacheIfNeeded: @escaping () -> Void
    ) -> Coordinators {
        let startup = AppStartupCoordinator(
            isTesting: isTesting,
            refreshHealthAuthorization: refreshHealthAuthorization,
            refreshMotionAuthorization: refreshMotionAuthorization,
            scheduleAppRefresh: scheduleAppRefresh,
            startWatchSync: startWatchSync,
            startStepTracking: { await trackingService.start() },
            performInitialSync: {
                do {
                    _ = try await performAutomaticSync()
                } catch {
                    Loggers.sync.error("sync.initial_sync_failed", metadata: ["error": error.localizedDescription])
                }
            }
        )
        let lifecycle = AppLifecycleCoordinator(
            isTesting: isTesting,
            isOnboardingCompleted: isOnboardingCompleted,
            isStartupComplete: { startup.hasCompletedStartup },
            refreshHealthAuthorization: refreshHealthAuthorization,
            refreshMotionAuthorization: refreshMotionAuthorization,
            refreshAIAvailability: refreshAIAvailability,
            refreshCoachSession: refreshCoachSession,
            clearInsightCacheIfNeeded: clearInsightCacheIfNeeded,
            refreshTodayData: { await trackingService.refreshTodayData() },
            refreshStreak: { await trackingService.refreshStreak() },
            performForegroundRefresh: {
                do {
                    let performedFullSync = try await performAutomaticSync()
                    guard performedFullSync else { return }
                } catch {
                    Loggers.sync.error("sync.foreground_refresh_failed", metadata: [
                        "error": error.localizedDescription
                    ])
                    return
                }
                _ = await trackingService.refreshWeeklySummaries()
            },
            flushSharedData: { trackingService.flushSharedData() },
            skipDataRefreshOnInitialActive: true
        )
        return Coordinators(startup: startup, lifecycle: lifecycle)
    }
}

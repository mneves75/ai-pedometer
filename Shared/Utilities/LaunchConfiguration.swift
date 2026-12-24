import Foundation
import Observation

/// Launch arguments for UI tests, screenshots and manual checks. They count only together with `-ui-testing`.
enum LaunchFlag: String {
    case uiTesting = "-ui-testing"
    case resetState = "-reset-state"
    case skipOnboarding = "-skip-onboarding"
    case healthKitSyncOff = "-force-healthkit-sync-off"
    case healthKitSyncOn = "-force-healthkit-sync-on"
    /// Apple Intelligence supported but turned off, the one state whose screen offers Open Settings.
    case aiDisabled = "-force-ai-disabled"
    case goalSaveFailure = "-force-goal-save-failure"
    /// The real glass material instead of the plain one of UI tests.
    case productionGlass = "-use-production-glass"
    /// Both reminders on without permission for them, as after a restore to a new iPhone.
    case savedReminders = "-seed-saved-reminders"
    case badgeCelebration = "-seed-badge-celebration"
    case unfinishedWorkout = "-seed-unfinished-workout"
    /// Fixed numbers for watch screenshots, because a simulator phone counts no steps to send.
    case watchDemoPayload = "-watch-demo-payload"

    #if DEBUG
    /// Read once, because view bodies ask.
    private static let given: Set<LaunchFlag> = {
        let flags = Set(ProcessInfo.processInfo.arguments.compactMap(LaunchFlag.init))
        return flags.contains(.uiTesting) ? flags : []
    }()

    var isOn: Bool { Self.given.contains(self) }
    #else
    /// Anyone with Developer Mode can launch the app with arguments of their own, so a Release build knows none.
    var isOn: Bool { false }
    #endif
}

enum LaunchConfiguration {
    static var isUITesting: Bool { LaunchFlag.uiTesting.isOn }

    /// A UI test, or a unit test, which runs inside the app.
    #if DEBUG
    static let isTesting = isUITesting || ProcessInfo.processInfo.environment.keys.contains { $0.hasPrefix("XCTest") }
    #else
    static let isTesting = false
    #endif
}

enum DemoModeKeys {
    static let useFakeData = "demo_mode_fake_data"
}

/// Made-up health data: always in UI tests, and in Debug builds from a switch in Settings.
@MainActor
@Observable
final class DemoModeStore {
    @ObservationIgnored private let userDefaults: UserDefaults

    var useFakeData: Bool {
        didSet { userDefaults.set(useFakeData, forKey: DemoModeKeys.useFakeData) }
    }

    var shouldUseFakeData: Bool { useFakeData || LaunchConfiguration.isUITesting }

    init(userDefaults: UserDefaults = UserDefaults(suiteName: AppConstants.appGroupID) ?? .standard) {
        self.userDefaults = userDefaults
        #if DEBUG
        useFakeData = userDefaults.bool(forKey: DemoModeKeys.useFakeData)
        #else
        // A Debug build may have left the switch on.
        useFakeData = false
        #endif
    }
}

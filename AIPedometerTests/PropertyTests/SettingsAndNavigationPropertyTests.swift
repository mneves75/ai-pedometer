import Foundation
import Testing

@testable import AIPedometer

@Suite("Property: Settings SideEffects and Tab Navigation")
@MainActor
struct SettingsAndNavigationPropertyTests {
    @Test("Smart reminder recovery never drops a saved enabled preference when AI is temporarily unavailable")
    func smartReminderRecoveryPreservesPreferenceInvariants() {
        let availabilities: [AIModelAvailability] = [
            .checking, .available,
            .unavailable(reason: .deviceNotEligible),
            .unavailable(reason: .appleIntelligenceNotEnabled),
            .unavailable(reason: .modelNotReady),
            .unavailable(reason: .unknown)
        ]

        for availability in availabilities {
            for smartEnabled in [false, true] {
                for dailyEnabled in [false, true] {
                    let reschedule = SettingsSideEffects.savedRemindersToReschedule(
                        dailyEnabled: dailyEnabled, smartEnabled: smartEnabled, aiAvailability: availability
                    )
                    #expect(reschedule.daily == dailyEnabled)
                    #expect(reschedule.smart == (smartEnabled && availability == .available))
                }
                for suspended in [false, true] {
                    let action = SettingsSideEffects.suspendedSmartReminderAction(
                        isSuspended: suspended, isEnabled: smartEnabled, aiAvailability: availability
                    )
                    #expect((action == .clear) == (suspended && !smartEnabled))
                    #expect((action == .resume) == (suspended && smartEnabled && availability == .available))
                }
            }
        }
    }

    @Test("MainTabView layout transitions always normalize to a supported tab for compact and regular layouts")
    func mainTabTransitionsPreserveValidSelection() {
        let layouts: [MainTabView.Layout] = [.compact, .regular]
        let allTabs = MainTabView.Tab.allCases

        for seed: UInt64 in 1...120 {
            var rng = SeededGenerator(seed: seed)
            var selection = rng.nextElement(from: allTabs)
            var preferredRegular = rng.nextElement(from: allTabs)

            for _ in 0..<25 {
                let targetLayout = rng.nextElement(from: layouts)
                let result = MainTabView.transitionedSelection(
                    selection,
                    preferredRegularSelection: preferredRegular,
                    to: targetLayout
                )
                selection = result.selection
                preferredRegular = result.preferredRegularSelection

                switch targetLayout {
                case .compact:
                    #expect(selection.isPhoneTab)
                case .regular:
                    #expect(selection.isTabletTab)
                }
            }
        }
    }
}

import Foundation
import Testing

@testable import AIPedometer

@Suite("Property: Settings SideEffects and Tab Navigation")
@MainActor
struct SettingsAndNavigationPropertyTests {
    @Test("Smart reminder recovery never drops a saved enabled preference when AI is temporarily unavailable")
    func smartReminderRecoveryPreservesPreferenceInvariants() {
        let availabilities: [AIModelAvailability] = [
            .available,
            .unavailable(reason: .deviceNotEligible),
            .unavailable(reason: .appleIntelligenceNotEnabled),
            .unavailable(reason: .modelNotReady)
        ]

        for seed: UInt64 in 1...100 {
            var rng = SeededGenerator(seed: seed)
            let dailyEnabled = rng.nextBool()
            let smartEnabled = rng.nextBool()
            let isSuspended = rng.nextBool()
            let availability = rng.nextElement(from: availabilities)

            let reschedule = SettingsSideEffects.savedRemindersToReschedule(
                dailyEnabled: dailyEnabled,
                smartEnabled: smartEnabled,
                aiAvailability: availability
            )
            #expect(reschedule.daily == dailyEnabled)
            if !availability.isAvailable {
                #expect(!reschedule.smart)
            } else {
                #expect(reschedule.smart == smartEnabled)
            }

            let action = SettingsSideEffects.suspendedSmartReminderAction(
                isSuspended: isSuspended,
                isEnabled: smartEnabled,
                aiAvailability: availability
            )
            if !isSuspended {
                #expect(action == .none)
            } else if !smartEnabled {
                #expect(action == .clear)
            } else if availability.isAvailable {
                #expect(action == .resume)
            } else {
                // Critical invariant: enabled preference suspended while AI unavailable stays suspended, never cleared.
                #expect(action == .none)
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

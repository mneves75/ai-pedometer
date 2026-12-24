import Foundation
import Testing

@testable import AIPedometer

@Suite("Property: Tab navigation")
@MainActor
struct NavigationPropertyTests {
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

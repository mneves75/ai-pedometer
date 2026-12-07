import Foundation
import Testing

@testable import AIPedometer

struct ActivityTrackingModeTests {
    @Test
    func unitNamesAreDistinct() {
        let stepsUnit = ActivityTrackingMode.steps.unitName
        let wheelchairUnit = ActivityTrackingMode.wheelchairPushes.unitName
        #expect(stepsUnit != wheelchairUnit)
    }
}

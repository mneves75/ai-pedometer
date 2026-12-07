import Testing

@testable import AIPedometer

/// Work ceilings for the launch paths measured by `HillclimbPerformanceTests`. Lower a ceiling
/// when a change removes work so a regression back to the old count fails here.
@Suite("Hillclimb work budgets", .serialized)
@MainActor
struct HillclimbBudgetTests {
    @Test("Cold start stays within its work budget")
    func coldStartBudget() async {
        let metrics = await HillclimbLaunchRig().coldStart()
        #expect(metrics.fetchSteps <= 1)
        #expect(metrics.authRefreshes + metrics.authRequests <= 2)
        #expect(metrics.streakRuns <= 1)
        #expect(metrics.appGroupWrites <= 2)
        #expect(metrics.watchSends <= 2)
    }

    @Test("Foreground resume stays within its work budget")
    func resumeBudget() async {
        let rig = HillclimbLaunchRig()
        _ = await rig.coldStart()
        let metrics = await rig.resume()
        #expect(metrics.fetchSteps <= 1)
        #expect(metrics.authRefreshes + metrics.authRequests <= 2)
        #expect(metrics.streakRuns <= 1)
        #expect(metrics.appGroupWrites <= 1)
        #expect(metrics.watchSends <= 2)
    }

    @Test("Dashboard re-appearance stays within its work budget")
    func dashboardReappearBudget() async {
        let rig = HillclimbLaunchRig()
        _ = await rig.coldStart()
        let metrics = await rig.dashboardReappear()
        #expect(metrics.fetchSteps <= 1)
        #expect(metrics.authRefreshes + metrics.authRequests <= 1)
        #expect(metrics.appGroupWrites == 0)
        #expect(metrics.watchSends <= 1)
    }
}

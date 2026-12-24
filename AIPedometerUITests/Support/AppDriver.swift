import XCTest

/// Launches the app on synthetic data and finds things by accessibility identifier.
///
/// A lookup costs one snapshot of the screen, about 80 ms on a hosted runner, so the driver asks once for
/// any element type instead of once per type. It polls `exists` because `waitForExistence` sleeps for a
/// second before its first look, even when the element is already there.
@MainActor
final class AppDriver {
    enum MainTab: String {
        case dashboard, history, workouts, badges, aiCoach, settings, more

        fileprivate var screen: String {
            switch self {
            case .dashboard: A11yID.Dashboard.view
            case .history: A11yID.History.marker
            case .workouts: A11yID.Workouts.scroll
            case .badges: A11yID.Badges.marker
            case .aiCoach: A11yID.AICoach.marker
            case .settings: A11yID.Settings.marker
            case .more: A11yID.More.marker
            }
        }

        fileprivate static let phoneOrder: [MainTab] = [.dashboard, .history, .workouts, .aiCoach, .more]
    }

    let app: XCUIApplication
    let usesSidebar = UIDevice.current.userInterfaceIdiom == .pad
    private unowned let test: XCTestCase

    init(test: XCTestCase, app: XCUIApplication = XCUIApplication()) {
        self.test = test
        self.app = app
    }

    /// Assigns every argument again, so a fixture from an earlier launch cannot leak into this one.
    func launch(skipOnboarding: Bool = true, arguments: [String] = []) {
        app.launchArguments = ["-ui-testing", "-reset-state", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            + (skipOnboarding ? ["-skip-onboarding"] : [])
            + arguments
        app.launch()
        if skipOnboarding {
            expectMainShell()
        } else {
            expect(A11yID.Onboarding.nextButton, timeout: 30)
        }
    }

    // MARK: - Lookup

    func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    static func wait(upTo timeout: TimeInterval, until condition: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while !condition() {
            guard Date() < deadline else { return false }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        return true
    }

    @discardableResult
    func expect(
        _ element: XCUIElement,
        timeout: TimeInterval = 10,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        XCTAssertTrue(Self.wait(upTo: timeout) { element.exists }, "\(element) did not appear", file: file, line: line)
        return element
    }

    @discardableResult
    func expect(
        _ id: String,
        timeout: TimeInterval = 10,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        expect(element(id), timeout: timeout, file: file, line: line)
    }

    func expectGone(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(Self.wait(upTo: 10) { !element.exists }, "\(element) did not go away", file: file, line: line)
    }

    func expectMainShell(file: StaticString = #filePath, line: UInt = #line) {
        expect(usesSidebar ? A11yID.mainSplitView : A11yID.mainTabBar, timeout: 30, file: file, line: line)
        expect(A11yID.Dashboard.view, file: file, line: line)
    }

    // MARK: - Actions

    func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        expect(id, file: file, line: line).tap()
    }

    /// Lists create rows only as they come into view.
    @discardableResult
    func scrollTo(_ id: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let target = element(id)
        for _ in 0..<10 where !target.exists { app.swipeUp() }
        XCTAssertTrue(target.exists, "\(id) not found by scrolling", file: file, line: line)
        return target
    }

    /// One tap, for a test of what that tap does. `openTab` tries again.
    func tapTab(_ tab: MainTab) {
        button(for: tab).tap()
    }

    private func button(for tab: MainTab) -> XCUIElement {
        let button = app.buttons[A11yID.tab(tab.rawValue)].firstMatch
        if !button.exists, let index = MainTab.phoneOrder.firstIndex(of: tab) {
            // SwiftUI can drop the identifier of a Tab label. The order is part of the navigation contract,
            // and the caller still proves which tab opened by its screen marker.
            return app.tabBars.buttons.element(boundBy: index)
        }
        return button
    }

    /// On iPhone, tapping the selected tab again returns its stack to the root.
    func openTab(_ tab: MainTab, file: StaticString = #filePath, line: UInt = #line) {
        let button = button(for: tab)
        let screen = element(tab.screen)
        for _ in 0..<2 {
            button.tap()
            if Self.wait(upTo: 5, until: { screen.exists }) { return }
        }
        XCTFail("\(tab) did not open", file: file, line: line)
    }

    func openSettings() {
        if usesSidebar {
            openTab(.settings)
        } else {
            openTab(.more)
            tap(A11yID.More.settingsRowLabel)
            expect(A11yID.Settings.marker)
        }
    }

    func openBadges() {
        if usesSidebar {
            openTab(.badges)
        } else {
            openTab(.more)
            tap(A11yID.More.badgesRowLabel)
            expect(A11yID.Badges.marker)
        }
    }

    func captureScreen(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        test.add(attachment)
    }
}

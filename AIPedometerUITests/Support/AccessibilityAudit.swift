import XCTest

/// Runs Apple's accessibility audit and accepts only the misreports listed here, each inspected by hand.
@MainActor
extension AIPedometerUITests {
    func audit(_ app: XCUIApplication, excluding excluded: XCUIAccessibilityAuditType = []) throws {
        var types: XCUIAccessibilityAuditType = app.frame.width < 1_024
            ? .all
            // Xcode 27 reports iPad contrast issues without an element, frame, label or identifier, so they
            // cannot be classified. iPhone keeps the full contrast audit.
            : [.elementDetection, .hitRegion, .sufficientElementDescription, .dynamicType, .textClipped, .trait]
        types.subtract(excluded)

        try app.performAccessibilityAudit(for: types) { issue in
            let accepted = self.isMisreport(issue)
                || (issue.auditType == .contrast && self.isBehindBars(issue.element, in: app))
            if !accepted {
                let diagnostic = XCTAttachment(
                    string: "\(issue.auditType)\n\(String(describing: issue.element))\n\(app.debugDescription)"
                )
                diagnostic.name = "Accessibility audit issue"
                diagnostic.lifetime = .keepAlways
                self.add(diagnostic)
            }
            return accepted
        }
    }

    /// Holds before lifting, so there is no momentum and the audit measures settled content. Text scrolled
    /// under production glass trips the scroll-edge contrast misreport, so contrast is audited at rest only.
    func scrollAndAudit(_ app: XCUIApplication) throws {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.5)
        try audit(app, excluding: .contrast)
    }

    private func isMisreport(_ issue: XCUIAccessibilityAuditIssue) -> Bool {
        guard let id = issue.element?.identifier else { return false }
        let statTexts = [
            A11yID.Dashboard.distanceStatCard,
            A11yID.Dashboard.caloriesStatCard,
            A11yID.Dashboard.floorsStatCard,
            A11yID.Dashboard.heartRateStatCard,
            A11yID.Dashboard.streakStatCard,
        ].flatMap { [A11yID.Dashboard.statCardValue($0), A11yID.Dashboard.statCardTitle($0)] }

        switch issue.auditType {
        case .contrast:
            // Opaque text on a light surface, or a black label on solid green (about 9:1), measured before
            // the glass under it is composited.
            return statTexts.contains(id) || [
                A11yID.Dashboard.healthBannerDescription,
                A11yID.Dashboard.healthBannerGrantAccessButton,
                A11yID.Dashboard.progressValue,
                A11yID.Dashboard.progressGoal,
                A11yID.Onboarding.goalNote,
                A11yID.Onboarding.permissionsExplanation,
                A11yID.Workouts.recoveryMessage,
                A11yID.Workouts.routeImportButtonLabel,
                A11yID.Workouts.routeImportDescription,
            ].contains(id)
        case .elementDetection, .dynamicType:
            // A stat card is one element whose label reads both texts, in semantic fonts that grow with it.
            return statTexts.contains(id)
        default:
            return false
        }
    }

    /// Content may scroll behind the translucent bars. It is audited at rest, not in the composited frame.
    private func isBehindBars(_ element: XCUIElement?, in app: XCUIApplication) -> Bool {
        guard let frame = element?.frame else { return false }
        let tabBar = app.tabBars.firstMatch
        let navigationBar = app.navigationBars.firstMatch
        // The scroll-edge effect reaches past each bar.
        return isBehind(tabBar, above: 44, below: 0, controls: [tabBar.buttons], frame: frame)
            || isBehind(
                navigationBar,
                above: 0,
                below: 16,
                controls: [navigationBar.buttons, navigationBar.staticTexts],
                frame: frame
            )
    }

    private func isBehind(
        _ bar: XCUIElement,
        above: CGFloat,
        below: CGFloat,
        controls: [XCUIElementQuery],
        frame: CGRect
    ) -> Bool {
        guard bar.exists else { return false }
        var band = bar.frame
        band.origin.y -= above
        band.size.height += above + below
        if band.contains(frame) {
            return !controls.flatMap(\.allElementsBoundByIndex).contains { $0.frame.contains(frame) }
        }
        return band.intersects(frame) && !frame.contains(band)
    }
}

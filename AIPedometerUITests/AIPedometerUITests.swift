import XCTest

/// Each launch costs several seconds on a hosted runner, so a test walks one flow from start to end and
/// names its steps. Everything runs in English on the app's synthetic data.
@MainActor
final class AIPedometerUITests: XCTestCase {
    private lazy var driver = AppDriver(test: self)
    private var app: XCUIApplication { driver.app }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func step(_ name: String, _ body: () throws -> Void) rethrows {
        try XCTContext.runActivity(named: name) { _ in try body() }
    }

    // MARK: - Onboarding

    func testOnboardingSetsTheGoalAndPassesTheAccessibilityAudit() throws {
        // An audit reports every issue on a page; stopping at the first would hide the rest.
        continueAfterFailure = true
        driver.launch(skipOnboarding: false, arguments: ["-use-production-glass"])

        try step("Welcome") {
            driver.captureScreen(named: "Onboarding - Welcome")
            try audit(app)
            driver.tap(A11yID.Onboarding.nextButton)
        }
        try step("Goal") {
            let slider = driver.expect(app.sliders[A11yID.GoalPicker.slider])
            XCTAssertEqual(slider.label, "Daily steps goal")
            XCTAssertFalse(driver.expect(A11yID.Onboarding.goalNote).label.isEmpty)
            driver.captureScreen(named: "Onboarding - Goal")
            try audit(app)

            let preset = driver.expect(app.buttons[A11yID.GoalPicker.preset(12_500)])
            preset.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.08)).press(forDuration: 0.2)
            XCTAssertTrue(preset.isSelected)
            XCTAssertEqual(slider.value as? String, "12,500 steps")
            driver.tap(A11yID.Onboarding.nextButton)
        }
        try step("Apple Health") {
            // A pre-permission screen: one forward action titled like "Continue" and no way around the
            // system alert (HIG, Privacy > Pre-alert screens).
            let forward = driver.expect(app.buttons[A11yID.Onboarding.getStartedButton])
            XCTAssertEqual(forward.label, "Continue")
            driver.expect(A11yID.Onboarding.permissionsExplanation)
            XCTAssertFalse(app.buttons[A11yID.Onboarding.skipButton].exists)
            XCTAssertFalse(app.buttons["Grant Access"].exists)
            driver.captureScreen(named: "Onboarding - Permissions")
            try audit(app)
            forward.tap()
        }
        step("Dashboard shows the chosen goal") {
            driver.expectMainShell()
            driver.expect(A11yID.Dashboard.goal(12_500))
        }
    }

    func testOnboardingStaysOpenWhenTheGoalCannotBeSaved() throws {
        driver.launch(skipOnboarding: false, arguments: ["-force-goal-save-failure", "-use-production-glass"])
        let alert = app.alerts.firstMatch

        try step("Skip") {
            driver.tap(A11yID.Onboarding.skipButton)
            driver.expect(alert)
            XCTAssertTrue(alert.staticTexts["Unable to save goal. Please try again."].exists)
            driver.captureScreen(named: "Onboarding - Save-error alert")
            // The system draws the alert, so its text sizes are not ours to audit.
            try audit(app, excluding: .dynamicType)
            alert.buttons.firstMatch.tap()
            driver.expectGone(alert)
        }
        step("Continue") {
            driver.tap(A11yID.Onboarding.nextButton)
            driver.expect(A11yID.GoalPicker.slider)
            driver.tap(A11yID.Onboarding.nextButton)
            driver.tap(A11yID.Onboarding.getStartedButton)
            driver.expect(alert).buttons.firstMatch.tap()
            driver.expectGone(alert)
            XCTAssertTrue(app.buttons[A11yID.Onboarding.getStartedButton].isHittable)
            XCTAssertFalse(driver.element(A11yID.Dashboard.view).exists)
        }
    }

    // MARK: - Navigation

    func testTabs() throws {
        driver.launch()
        var historySteps = ""

        try step("Dashboard") {
            let marker = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH %@", "dashboard_steps_"))
                .firstMatch
            let steps = try XCTUnwrap(Int(driver.expect(marker).identifier.dropFirst("dashboard_steps_".count)))
            historySteps = A11yID.History.todaySteps(steps)
            driver.captureScreen(named: "Dashboard")
        }
        step("History shows the dashboard's steps") {
            driver.openTab(.history)
            driver.expect(historySteps)
            driver.captureScreen(named: "History")
        }
        step("Workouts") {
            driver.openTab(.workouts)
            let start = driver.expect(app.buttons[A11yID.Workouts.startWorkoutButton])
            XCTAssertTrue(start.isHittable)
            if !driver.usesSidebar {
                XCTAssertLessThanOrEqual(start.frame.maxY, app.tabBars.firstMatch.frame.minY)
            }
            driver.expect(A11yID.Workouts.routeImportCard)
            driver.expect(A11yID.Workouts.routeImportButton)
            driver.captureScreen(named: "Workouts")
        }
        step("A training plan, without Apple Intelligence, becomes today's plan") {
            driver.tap(A11yID.Workouts.trainingPlansCard)
            driver.expect(A11yID.TrainingPlans.marker)
            driver.tap(A11yID.TrainingPlans.createButton)
            driver.expect(app.buttons["Create"]).tap()
            driver.expect(app.staticTexts["Active"])
            driver.captureScreen(named: "Training Plans")
            driver.openTab(.workouts)
            driver.expect(app.staticTexts["Reach 10,000 Steps Daily"])
        }
        step("AI Coach") {
            driver.openTab(.aiCoach)
            driver.captureScreen(named: "AI Coach")
        }
    }

    /// The iPad has one stack for every sidebar item, so CI also runs this test there.
    func testAnotherTabReplacesPushedScreens() throws {
        driver.launch()

        step("A training plan, two screens deep") {
            driver.openTab(.workouts)
            driver.tap(A11yID.Workouts.trainingPlansCard)
            driver.expect(A11yID.TrainingPlans.marker)
            driver.tap(A11yID.TrainingPlans.createButton)
            let create = driver.expect(app.buttons["Create"])
            create.tap()
            driver.expectGone(create)
            driver.expect(app.staticTexts["Reach 10,000 Steps Daily"].firstMatch).tap()
            let plan = driver.expect(app.buttons["Pause Plan"])
            driver.tapTab(.aiCoach)
            driver.expect(A11yID.AICoach.marker)
            driver.expectGone(plan)
            driver.captureScreen(named: "AI Coach after a training plan")
        }
        step("About, one screen deep") {
            driver.openSettings()
            driver.scrollTo(A11yID.Settings.aboutRow).tap()
            let about = driver.expect(A11yID.About.view)
            driver.tapTab(.history)
            driver.expect(A11yID.History.marker)
            driver.expectGone(about)
            driver.captureScreen(named: "History after About")
        }
    }

    func testSettingsAboutAndBadges() throws {
        driver.launch(arguments: ["-seed-badge-celebration"])

        step("Settings") {
            driver.openSettings()
            driver.captureScreen(named: "Settings")
            driver.expect(A11yID.Settings.dailyGoalRow)
            driver.scrollTo(A11yID.Settings.healthKitSyncToggle)
        }
        step("Health access help") {
            driver.scrollTo(A11yID.Settings.healthAccessRow).tap()
            driver.expect(A11yID.HealthAccessHelp.view)
            driver.captureScreen(named: "Health Access Help")
            driver.tap(A11yID.HealthAccessHelp.doneButton)
            driver.expectGone(driver.element(A11yID.HealthAccessHelp.view))
        }
        step("About, with the Tip Jar") {
            driver.scrollTo(A11yID.Settings.aboutRow).tap()
            driver.expect(A11yID.About.view)
            if !driver.usesSidebar {
                driver.openTab(.more)
                driver.captureScreen(named: "More")
                driver.tap(A11yID.More.supportRowLabel)
                driver.expect(A11yID.About.view)
            }
            driver.scrollTo(A11yID.About.tipJarCoffeeButton)
            driver.captureScreen(named: "About - Tip Jar")
        }
        step("A swiped-away celebration leaves the badges usable") {
            driver.openBadges()
            let celebration = driver.expect(app.buttons["Continue"])
            driver.captureScreen(named: "Badges - Celebration")
            let window = app.windows.firstMatch
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)).press(
                forDuration: 0.1,
                thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
            )
            driver.expectGone(celebration)
            driver.captureScreen(named: "Badges")
            driver.expect(app.buttons["5K Steps"].firstMatch).tap()
            driver.expect(app.staticTexts["Badge Details"])
            driver.captureScreen(named: "Badges - Details")
        }
    }

    // MARK: - Preferences

    func testGoalEditorCanRetryAfterRepeatedSaveFailure() {
        driver.launch(arguments: ["-force-goal-save-failure"])
        driver.openSettings()
        driver.tap(A11yID.Settings.dailyGoalRow)
        driver.expect(app.sliders[A11yID.GoalPicker.slider]).adjust(toNormalizedSliderPosition: 0)
        driver.tap(A11yID.GoalPicker.saveButton)
        let failure = app.staticTexts["Unable to save goal. Please try again."]
        driver.expect(failure)
        driver.expect(app.buttons["Try Again"]).tap()
        driver.expect(failure)
        XCTAssertTrue(driver.expect(A11yID.GoalPicker.saveButton).isEnabled)
        driver.tap("goal_editor_cancel_button")
        driver.expectGone(failure)
        driver.openTab(.dashboard)
        driver.expect(A11yID.Dashboard.goal(10_000))
    }

    func testGoalEditorUpdatesTheDashboardAndSurvivesARelaunch() throws {
        driver.launch()
        driver.expect(A11yID.Dashboard.goal(10_000))

        step("Save the lowest goal") {
            driver.openSettings()
            driver.tap(A11yID.Settings.dailyGoalRow)
            driver.expect(app.sliders[A11yID.GoalPicker.slider]).adjust(toNormalizedSliderPosition: 0)
            driver.tap(A11yID.GoalPicker.saveButton)
            driver.openTab(.dashboard)
            driver.expect(A11yID.Dashboard.goal(1_000))
        }
        step("Relaunch without resetting") {
            app.launchArguments.removeAll { $0 == "-reset-state" }
            app.launch()
            driver.expectMainShell()
            driver.expect(A11yID.Dashboard.goal(1_000))
        }
    }

    /// A US-region phone set to Metric with a "1.234,56" Number Format: iOS keeps both as preferences outside
    /// the locale identifier. These argument-domain keys are Apple's documented way to pin that state in tests
    /// (not API for shipping code). 1.0.2 rendered "3,788mi" and "8.000 of 10,000 steps" here.
    func testNumbersFollowTheMeasurementAndNumberFormatPreferences() throws {
        driver.launch(arguments: [
            "-force-healthkit-sync-on",
            "-AppleMetricUnits", "<true/>",
            "-AppleMeasurementUnits", "Centimeters",
            "-AppleICUNumberSymbols", "{ 0 = \",\"; 1 = \".\"; 10 = \",\"; 17 = \".\"; }",
        ])

        step("Dashboard") {
            let distance = driver.expect(
                app.descendants(matching: .any)
                    .matching(NSPredicate(format: "label BEGINSWITH %@", "Distance:"))
                    .firstMatch
            ).label
            XCTAssertTrue(distance.hasSuffix("m"), distance)
            XCTAssertFalse(distance.contains("mi"), distance)

            let ring = driver.expect(app.descendants(matching: .any)["Daily steps progress"]).value as? String ?? ""
            XCTAssertTrue(ring.contains("10.000"), ring)
            XCTAssertFalse(ring.contains("10,000"), ring)
        }
        step("Goal editor") {
            driver.openSettings()
            driver.tap(A11yID.Settings.dailyGoalRow)
            let goal = driver.expect(app.sliders[A11yID.GoalPicker.slider]).value as? String ?? ""
            XCTAssertTrue(goal.contains("10.000"), goal)
        }
    }

    /// A fresh simulator install has never granted notifications (`.notDetermined`), the same state a
    /// restore to a new device or turning notifications off in iOS Settings leaves. Opening Settings must
    /// not clear reminders the user turned on; it explains why they are not delivered instead.
    func testSavedPreferencesSurviveMissingAccess() throws {
        driver.launch(arguments: ["-force-healthkit-sync-off", "-seed-saved-reminders"])

        step("History explains that sync is off") {
            driver.openTab(.history)
            driver.expect(A11yID.History.syncEnabled(false))
            driver.expect(A11yID.History.syncOffView)
            driver.captureScreen(named: "History - Sync Off")
        }
        step("Reminders stay on without notification permission") {
            driver.openSettings()
            // The notice appears only after Settings has read the permission, which is when the old code
            // wrote both preferences to false.
            driver.scrollTo(A11yID.Settings.notificationPermissionButton)
            driver.captureScreen(named: "Settings - Reminders Without Permission")
            for id in [A11yID.Settings.notificationsToggle, A11yID.Settings.smartNotificationsToggle] {
                driver.scrollTo(id)
                XCTAssertEqual(app.switches[id].value as? String, "Enabled", "\(id) was cleared without user action")
            }
        }
    }

    // MARK: - Workouts

    func testWorkoutCanBeDiscardedOrFinished() throws {
        driver.launch()
        driver.openTab(.workouts)
        let end = app.buttons[A11yID.ActiveWorkout.endButton]

        step("Discard keeps no history") {
            driver.tap(A11yID.Workouts.startWorkoutButton)
            driver.expect(end)
            driver.captureScreen(named: "Active Workout")
            driver.expect(app.navigationBars.buttons["Discard Workout"]).tap()
            driver.tap(A11yID.ActiveWorkout.confirmDiscardButton)
            driver.expectGone(end)
            driver.expect(A11yID.Workouts.recentWorkoutsEmptyState)
        }
        step("Finish adds the workout to the recent list") {
            driver.tap(A11yID.Workouts.startWorkoutButton)
            driver.expect(end).tap()
            let confirm = app.buttons[A11yID.ActiveWorkout.confirmEndButton]
            driver.expect(confirm)
            if app.buttons["Cancel"].firstMatch.exists {
                app.buttons["Cancel"].firstMatch.tap()
            } else {
                // A popover dismisses when the user taps outside it.
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
            }
            driver.expectGone(confirm)
            XCTAssertTrue(end.isHittable)
            end.tap()
            driver.tap(A11yID.ActiveWorkout.confirmEndButton)
            driver.expectGone(end)
            driver.expect(A11yID.Workouts.recentWorkoutsCarousel)
            XCTAssertFalse(driver.element(A11yID.Workouts.recentWorkoutsEmptyState).exists)
        }
    }

    func testRecoveredWorkoutCanBeFinishedAndPassesTheAccessibilityAudit() throws {
        continueAfterFailure = true
        driver.launch(arguments: ["-seed-unfinished-workout", "-use-production-glass"])

        try step("Dashboard audit") {
            try audit(app)
            try scrollAndAudit(app)
        }
        try step("Workouts audit") {
            driver.openTab(.workouts)
            driver.expect(A11yID.Workouts.recoveryCard)
            try audit(app)
            // The route card starts behind the tab bar.
            try scrollAndAudit(app)
        }
        step("Finish") {
            driver.tap(A11yID.Workouts.finishRecoveredWorkoutButton)
            driver.expectGone(driver.element(A11yID.Workouts.recoveryCard))
            driver.expect(A11yID.Workouts.recentWorkoutsCarousel)
        }
    }

    func testRecoveredWorkoutCanBeDiscarded() throws {
        driver.launch(arguments: ["-seed-unfinished-workout"])

        driver.openTab(.workouts)
        driver.tap(A11yID.Workouts.discardRecoveredWorkoutButton)
        driver.tap(A11yID.Workouts.confirmDiscardRecoveredWorkoutButton)
        driver.expectGone(driver.element(A11yID.Workouts.recoveryCard))
        driver.expect(A11yID.Workouts.startWorkoutButton)
        driver.expect(A11yID.Workouts.recentWorkoutsEmptyState)
    }

    // MARK: - AI availability

    func testWithoutAppleIntelligenceAndThenAFreshOnboardingSkip() throws {
        driver.launch(arguments: ["-force-ai-disabled"])

        step("The Dashboard keeps its advice, and only the coach asks for Apple Intelligence") {
            driver.expect(app.staticTexts["Your Day"])
            driver.openTab(.aiCoach)
            driver.expect(A11yID.AICoach.unavailableState)
            driver.expect(app.buttons["Open Settings"])
            XCTAssertFalse(driver.element(A11yID.AICoach.input).exists)
            XCTAssertFalse(driver.element(A11yID.AICoach.sendButton).exists)
        }
        step("The next launch starts clean, and onboarding can be skipped") {
            let next = AppDriver(test: self, app: app)
            next.launch(skipOnboarding: false)
            XCTAssertFalse(app.launchArguments.contains("-force-ai-disabled"))
            next.tap(A11yID.Onboarding.skipButton)
            next.expectMainShell()
        }
    }
}

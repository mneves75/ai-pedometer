import SwiftUI
import UIKit
import UserNotifications

struct SettingsView: View {
    @AppStorage(AppConstants.UserDefaultsKeys.onboardingCompleted) private var onboardingCompleted = true
    @AppStorage(AppConstants.UserDefaultsKeys.activityTrackingMode) private var activityModeRaw = ActivityTrackingMode.steps.rawValue
    @AppStorage(AppConstants.UserDefaultsKeys.distanceEstimationMode) private var distanceModeRaw = DistanceEstimationMode.automatic.rawValue
    @AppStorage(AppConstants.UserDefaultsKeys.manualStepLengthMeters) private var manualStepLength = AppConstants.Defaults.manualStepLengthMeters
    @AppStorage(AppConstants.UserDefaultsKeys.healthKitSyncEnabled) private var healthKitEnabled = true
    @AppStorage(AppConstants.UserDefaultsKeys.notificationsEnabled) private var notificationsEnabled = false
    @AppStorage(AppConstants.UserDefaultsKeys.smartRemindersEnabled) private var smartRemindersEnabled = false
    // Set when delivery stopped because on-device AI became unavailable, so the reminder comes back when
    // it returns. Cleared whenever the user acts on the toggle.
    @AppStorage(AppConstants.UserDefaultsKeys.smartRemindersSuspended) private var smartRemindersSuspended = false
    @Environment(HealthKitAuthorization.self) private var healthAuthorization
    @Environment(StepTrackingService.self) private var trackingService
    @Environment(HealthKitSyncService.self) private var healthKitSyncService
    @Environment(DemoModeStore.self) private var demoModeStore
    @Environment(NotificationService.self) private var notificationService
    @Environment(SmartNotificationService.self) private var smartNotificationService
    @Environment(FoundationModelsService.self) private var aiService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPresented) private var isPresented
    @Environment(\.scenePhase) private var scenePhase
    private let appVersion = AppVersion()
    @State private var showGoalEditor = false
    /// The status from the last read in this launch. Starting from it puts the permission notice
    /// in place on the first frame, instead of pushing the rows below it once the read returns.
    private static var lastNotificationStatus: UNAuthorizationStatus?
    /// `nil` until the first read, so no permission notice flashes before the status is known.
    @State private var notificationStatus = SettingsView.lastNotificationStatus
    @State private var showNotificationAlert = false
    @State private var notificationAlertMessage = ""
    @State private var notificationAlertOffersSettings = false
    @State private var isUpdatingNotifications = false
    @State private var isUpdatingSmartReminders = false
    @State private var smartReminderUpdateGeneration = 0
    @State private var showHealthHelp = false

    private var activityMode: ActivityTrackingMode {
        get { ActivityTrackingMode(rawValue: activityModeRaw) ?? .steps }
        nonmutating set { activityModeRaw = newValue.rawValue }
    }

    private var distanceMode: DistanceEstimationMode {
        get { DistanceEstimationMode(rawValue: distanceModeRaw) ?? .automatic }
        nonmutating set { distanceModeRaw = newValue.rawValue }
    }

    private var showsCustomBackButton: Bool {
        isPresented && LaunchConfiguration.isUITesting()
    }

    var body: some View {
        List {
            goalsSection
            activityTrackingSection
            distanceEstimationSection
            permissionsSection
            aboutSection
            #if DEBUG
            debugSection
            #endif
        }
        .accessibilityIdentifier(A11yID.Settings.list)
        .uiTestMarker(A11yID.Settings.marker)
        .navigationTitle(L10n.localized("Settings", comment: "Settings navigation title"))
        .navigationBarBackButtonHidden(showsCustomBackButton)
        .toolbar {
            if showsCustomBackButton {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Label(L10n.localized("Back", comment: "Back button label"), systemImage: "chevron.backward")
                    }
                    .accessibilityIdentifier("settings_back_button")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(AmbientZenithBackground())
        .task {
            await refreshNotificationStatus()
            await healthAuthorization.refreshStatus()
        }
        .onChange(of: notificationStatus) { _, status in
            Self.lastNotificationStatus = status
        }
        .task(id: aiService.availability.isAvailable) {
            await enforceSmartReminderAccessIfNeeded()
        }
        .onChange(of: scenePhase) { _, phase in
            // Returning from iOS Settings is how permissions change; reread both.
            guard phase == .active else { return }
            Task {
                await refreshNotificationStatus()
                await healthAuthorization.refreshStatus()
            }
        }
        .sheet(isPresented: $showGoalEditor) {
            GoalEditorSheet(
                initialGoal: trackingService.currentGoal,
                unitName: activityMode.unitName
            ) { updatedGoal in
                SettingsSideEffects.persistGoalAndScheduleRefresh(
                    goal: updatedGoal,
                    persistGoal: { trackingService.updateGoal($0) },
                    refreshAfterSave: {
                        await trackingService.refreshStreak()
                        _ = await trackingService.refreshWeeklySummaries()
                    }
                )
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showHealthHelp) {
            HealthAccessHelpSheet()
        }
        .alert(L10n.localized("Notifications", comment: "Alert title for notification settings"), isPresented: $showNotificationAlert) {
            if notificationAlertOffersSettings {
                Button(L10n.localized("Open Settings", comment: "Button to open system settings")) {
                    openNotificationSettings()
                }
            }
            Button(L10n.localized("OK", comment: "Dismiss alert button"), role: .cancel) {}
        } message: {
            Text(notificationAlertMessage)
        }
    }

    private var goalsSection: some View {
        Section {
            Button {
                HapticService.shared.tap()
                showGoalEditor = true
            } label: {
                // LabeledContent stacks the value under the label once large text stops fitting.
                LabeledContent {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Text("\(trackingService.currentGoal.formattedSteps) \(activityMode.unitName)")
                            .font(DesignTokens.Typography.body.monospacedDigit())
                            .foregroundStyle(DesignTokens.Colors.textSecondary)
                        Image(systemName: "chevron.right")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(DesignTokens.Colors.textTertiary)
                            .accessibilityHidden(true)
                    }
                } label: {
                    Label(L10n.localized("Daily Goal"), systemImage: activityMode.iconName)
                        .foregroundStyle(DesignTokens.Colors.textPrimary)
                }
            }
            .accessibleButton(
                label: Localization.format(
                    "Daily Goal: %@ %@",
                    comment: "Accessibility label showing daily goal and unit",
                    trackingService.currentGoal.formattedSteps,
                    activityMode.unitName
                ),
                hint: L10n.localized("Tap to change your daily goal")
            )
            .accessibilityIdentifier(A11yID.Settings.dailyGoalRow)
        } header: {
            Text(L10n.localized("Goals", comment: "Settings section header"))
        }
        .listSectionSpacing(DesignTokens.Spacing.sm)
    }

    private var activityTrackingSection: some View {
        Section {
            ForEach(ActivityTrackingMode.allCases, id: \.self) { mode in
                SelectableSettingsRow(
                    symbol: mode.iconName,
                    title: mode.localizedName,
                    detail: mode.localizedDescription,
                    isSelected: activityMode == mode
                ) {
                    guard activityMode != mode else { return }
                    HapticService.shared.selection()
                    activityModeRaw = mode.rawValue
                    Task { await trackingService.applySettingsChange() }
                }
            }
        } header: {
            Text(L10n.localized("Activity Tracking", comment: "Settings section header for activity tracking"))
        } footer: {
            Text(L10n.localized("Wheelchair mode uses Apple Watch to measure daily pushes instead of steps.", comment: "Settings footer describing wheelchair mode"))
        }
        .listSectionSpacing(DesignTokens.Spacing.sm)
    }

    private var distanceEstimationSection: some View {
        Section {
            ForEach(DistanceEstimationMode.allCases, id: \.self) { mode in
                SelectableSettingsRow(
                    symbol: mode == .automatic ? "waveform.path.ecg" : "ruler",
                    title: mode.localizedName,
                    detail: mode == .automatic ? mode.localizedDescription : nil,
                    isSelected: distanceMode == mode
                ) {
                    guard distanceMode != mode else { return }
                    HapticService.shared.selection()
                    distanceModeRaw = mode.rawValue
                    Task { await trackingService.applySettingsChange() }
                }
            }

            if distanceMode == .manual {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    LabeledContent(
                        L10n.localized("Step Length", comment: "Settings label for step length"),
                        value: Formatters.stepLengthString(meters: manualStepLength)
                    )
                    .monospacedDigit()
                    Slider(
                        value: $manualStepLength,
                        in: 0.4...1.2,
                        step: 0.01,
                        onEditingChanged: { isEditing in
                            guard !isEditing else { return }
                            Task { await trackingService.applySettingsChange() }
                        }
                    )
                        .tint(DesignTokens.Colors.accent)
                        .accessibilityLabel(L10n.localized("Step Length", comment: "Settings label for step length"))
                        .accessibilityValue(Formatters.stepLengthString(meters: manualStepLength))
                        .onChange(of: manualStepLength) {
                            HapticService.shared.selection()
                        }
                }
            }
        } header: {
            Text(L10n.localized("Distance Estimation", comment: "Settings section header for distance estimation"))
        } footer: {
            if distanceMode == .automatic {
                Text(L10n.localized("Uses HealthKit data for more accurate distance tracking.", comment: "Settings footer when distance estimation is automatic"))
            } else {
                Text(L10n.localized("Distance is calculated by multiplying your step count by your step length.", comment: "Settings footer when distance estimation is manual"))
            }
        }
        .listSectionSpacing(DesignTokens.Spacing.sm)
    }

    private var permissionsSection: some View {
        Section {
            Toggle(isOn: $notificationsEnabled) {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Label(L10n.localized("Daily Goal Reminder", comment: "Settings toggle for daily reminder"), systemImage: "bell.fill")
                        .symbolRenderingMode(.multicolor)
                    Text(L10n.localized("Get a daily reminder to reach your step goal.", comment: "Daily reminder description"))
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(DesignTokens.Colors.textSecondary)
                }
            }
            .disabled(isUpdatingNotifications)
            .onChange(of: notificationsEnabled) { _, newValue in
                HapticService.shared.selection()
                Task { await updateDailyReminder(enabled: newValue) }
            }
            .accessibilityIdentifier(A11yID.Settings.notificationsToggle)
            .accessibilityLabel(L10n.localized("Daily Goal Reminder", comment: "Settings toggle for daily reminder"))
            .accessibilityValue(notificationsEnabled ? L10n.localized("Enabled", comment: "Accessibility value for enabled toggle") : L10n.localized("Disabled", comment: "Accessibility value for disabled toggle"))

            smartRemindersRow

            notificationPermissionNotice

            Button {
                showHealthHelp = true
            } label: {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    LabeledContent {
                        Text(healthAccessStatusText)
                            .foregroundStyle(DesignTokens.Colors.textSecondary)
                    } label: {
                        Label(L10n.localized("Health Access", comment: "Settings row label for HealthKit access"), systemImage: "heart.text.square")
                            .foregroundStyle(DesignTokens.Colors.accent)
                    }
                    if let detail = healthAccessDetailText {
                        Text(detail)
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(DesignTokens.Colors.textSecondary)
                    }
                }
            }
            .accessibilityLabel(L10n.localized("Health Access", comment: "Settings row label for HealthKit access"))
            .accessibilityValue(healthAccessStatusText)
            .accessibilityIdentifier(A11yID.Settings.healthAccessRow)

            Toggle(isOn: Binding(
                get: { healthKitEnabled },
                set: { enabled in
                    guard healthKitEnabled != enabled else { return }
                    healthKitEnabled = enabled
                    trackingService.invalidatePendingRefreshes()
                }
            )) {
                Label(L10n.localized("HealthKit Sync", comment: "Settings toggle for HealthKit synchronization"), systemImage: "heart.fill")
                    .foregroundStyle(DesignTokens.Colors.pink)
            }
            .onChange(of: healthKitEnabled) {
                HapticService.shared.selection()
                Loggers.sync.info(
                    "sync.toggle_updated",
                    metadata: ["enabled": "\(healthKitEnabled)"]
                )
                Task {
                    await SettingsSideEffects.applyHealthKitSyncChange(
                        enabled: healthKitEnabled,
                        refreshTodayData: { await trackingService.refreshTodayData() },
                        refreshWeeklySummaries: { _ = await trackingService.refreshWeeklySummaries() },
                        refreshAuthorization: { await healthAuthorization.refreshStatus() },
                        needsColdStartSync: { healthKitSyncService.needsColdStartSync() },
                        performColdStartSync: { try await healthKitSyncService.performColdStartSync() },
                        performPullToRefresh: { try await healthKitSyncService.performPullToRefresh() },
                        onError: { message in
                            Loggers.sync.error("sync.manual_trigger_failed", metadata: ["error": message])
                        }
                    )
                }
            }
            .accessibilityIdentifier(A11yID.Settings.healthKitSyncToggle)
            .accessibilityLabel(L10n.localized("HealthKit Sync", comment: "Settings toggle for HealthKit synchronization"))
            .applyIfNotUITesting {
                $0.accessibilityValue(
                    healthKitEnabled
                        ? L10n.localized("Enabled", comment: "Accessibility value for enabled toggle")
                        : L10n.localized("Disabled", comment: "Accessibility value for disabled toggle")
                )
            }
        } header: {
            Text(L10n.localized("Permissions", comment: "Settings section header"))
        }
        .listSectionSpacing(DesignTokens.Spacing.sm)
    }

    private var aboutSection: some View {
        Section {
            NavigationLink {
                AboutView()
            } label: {
                LabeledContent {
                    Text(appVersion.display)
                        .font(DesignTokens.Typography.body.monospacedDigit())
                        .foregroundStyle(DesignTokens.Colors.textSecondary)
                } label: {
                    Label(L10n.localized("About", comment: "Settings row that opens About screen"), systemImage: "info.circle")
                }
            }
            .accessibilityIdentifier(A11yID.Settings.aboutRow)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(L10n.localized("About", comment: "Settings row that opens About screen"))
            .accessibilityValue(appVersion.display)
        } header: {
            Text(L10n.localized("About", comment: "Settings section header"))
        }
        .listSectionSpacing(DesignTokens.Spacing.sm)
    }

    @ViewBuilder
    private var debugSection: some View {
        #if DEBUG
        @Bindable var demoModeStore = demoModeStore
        Section {
            NavigationLink {
                HealthKitDebugView()
            } label: {
                Label(L10n.localized("HealthKit Debug", comment: "Navigation label for HealthKit debug diagnostics view"), systemImage: "heart.text.square")
            }

            NavigationLink {
                UIStressGalleryView()
            } label: {
                Label { Text(verbatim: "UI Stress Gallery") } icon: { Image(systemName: "rectangle.3.group") }
            }

            Toggle(isOn: $demoModeStore.useFakeData) {
                HStack {
                    Image(systemName: "waveform.path.ecg.rectangle")
                        .foregroundStyle(DesignTokens.Colors.warning)
                        .frame(width: DesignTokens.IconSize.sm)
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                        Text(L10n.localized("Use Fake Data", comment: "Debug toggle for synthetic HealthKit data"))
                            .foregroundStyle(DesignTokens.Colors.textPrimary)
                        Text(L10n.localized("Synthetic HealthKit data", comment: "Fake data toggle description"))
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(DesignTokens.Colors.textSecondary)
                    }
                }
            }
            .accessibilityIdentifier(A11yID.Settings.demoFakeDataToggle)
            .onChange(of: demoModeStore.useFakeData) { _, _ in
                HapticService.shared.selection()
            }

            Button(role: .destructive) {
                HapticService.shared.error()
                onboardingCompleted = false
            } label: {
                Label(L10n.localized("Reset Onboarding", comment: "Debug button to reset onboarding state"), systemImage: "arrow.counterclockwise")
            }
            .accessibleButton(label: L10n.localized("Reset Onboarding", comment: "Debug button to reset onboarding state"), hint: L10n.localized("Resets the app to show onboarding again", comment: "Accessibility hint for reset onboarding button"))
        } header: {
            Text(L10n.localized("Debug", comment: "Settings section header for debug options"))
        } footer: {
            Text(L10n.localized("Fake Data uses synthetic HealthKit data for testing.", comment: "Debug section footer explaining demo options"))
        }
        .listSectionSpacing(DesignTokens.Spacing.sm)
        #else
        EmptyView()
        #endif
    }

    private var smartRemindersRow: some View {
        Group {
            Toggle(isOn: $smartRemindersEnabled) {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Label(L10n.localized("Smart Reminders", comment: "Settings toggle for AI reminders"), systemImage: "sparkles")
                        .foregroundStyle(DesignTokens.Colors.accent)
                    Text(L10n.localized("AI-generated reminders based on your progress.", comment: "Smart reminders description"))
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(DesignTokens.Colors.textSecondary)
                }
            }
            .disabled(isUpdatingSmartReminders || (!aiService.availability.isAvailable && !smartRemindersEnabled))
            .onChange(of: smartRemindersEnabled) { _, newValue in
                HapticService.shared.selection()
                Task { await updateSmartReminders(enabled: newValue) }
            }
            .accessibilityIdentifier(A11yID.Settings.smartNotificationsToggle)
            .accessibilityLabel(L10n.localized("Smart Reminders", comment: "Settings toggle for AI reminders"))
            .accessibilityValue(smartRemindersEnabled ? L10n.localized("Enabled", comment: "Accessibility value for enabled toggle") : L10n.localized("Disabled", comment: "Accessibility value for disabled toggle"))
            if case .unavailable(let reason) = aiService.availability {
                Text(reason.userFacingMessage)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
            }
        }
    }

    private var healthAccessStatusText: String {
        switch healthAuthorization.status {
        case .shouldRequest:
            return L10n.localized("Not Requested", comment: "Health access status when not requested")
        case .requested:
            return L10n.localized("Requested", comment: "Health access status when authorization was requested")
        case .unavailable:
            return L10n.localized("Unavailable", comment: "Health access status when unavailable")
        }
    }

    private var healthAccessDetailText: String? {
        switch healthAuthorization.status {
        case .shouldRequest:
            return L10n.localized("Tap to allow Health access.", comment: "Health access detail when not requested")
        case .requested:
            return L10n.localized(
                "Health access was already requested. If data isn't showing, enable it in Settings.",
                comment: "HealthKit authorization guidance after requesting"
            )
        case .unavailable:
            return L10n.localized(
                "Health data is not available on this device.",
                comment: "HealthKit not available error"
            )
        }
    }

    /// Reads the permission only. A reminder the user turned on stays on when iOS stops delivering it:
    /// only the user clears that preference, and delivery resumes when they allow notifications again.
    private func refreshNotificationStatus() async {
        notificationStatus = await notificationService.authorizationStatus()
    }

    /// Shown while a saved reminder cannot be delivered, with the one action that fixes it.
    @ViewBuilder
    private var notificationPermissionNotice: some View {
        if let status = notificationStatus, !status.allowsDelivery,
           notificationsEnabled || smartRemindersEnabled {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                Label(
                    status == .notDetermined
                        ? L10n.localized("Allow notifications so your reminders can be delivered.", comment: "Settings notice when reminders are on but notification permission was never granted")
                        : L10n.localized("Notifications are off for AI Pedometer in iOS Settings. Your reminders stay saved and resume when you turn notifications back on.", comment: "Settings notice when reminders are on but notifications are turned off in iOS Settings"),
                    systemImage: "bell.slash"
                )
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(DesignTokens.Colors.textSecondary)
                Button {
                    HapticService.shared.tap()
                    if status == .notDetermined {
                        Task { await allowNotificationsForSavedReminders() }
                    } else {
                        openNotificationSettings()
                    }
                } label: {
                    Text(status == .notDetermined
                        ? L10n.localized("Allow Notifications", comment: "Button that asks iOS for notification permission for saved reminders")
                        : L10n.localized("Open Settings", comment: "Button to open system settings"))
                }
                .accessibilityIdentifier(A11yID.Settings.notificationPermissionButton)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(A11yID.Settings.notificationPermissionNotice)
        }
    }

    /// The user asked for permission from the notice: schedule the reminders they had already turned on.
    private func allowNotificationsForSavedReminders() async {
        guard await ensureNotificationAuthorization() else { return }
        let plan = SettingsSideEffects.savedRemindersToReschedule(
            dailyEnabled: notificationsEnabled,
            smartEnabled: smartRemindersEnabled,
            aiAvailability: aiService.availability
        )
        if smartRemindersEnabled { smartRemindersSuspended = true }
        if plan.daily {
            await updateDailyReminder(enabled: true, restoringSaved: true)
        }
        if plan.smart {
            await resumeSavedSmartReminder()
        }
    }

    private func updateDailyReminder(enabled: Bool, restoringSaved: Bool = false) async {
        isUpdatingNotifications = true
        defer { isUpdatingNotifications = false }

        if enabled {
            if !restoringSaved, !(await ensureNotificationAuthorization()) {
                notificationsEnabled = false
                return
            }
            do {
                try await notificationService.scheduleDailyGoalReminder(
                    hour: AppConstants.Notifications.defaultDailyReminderHour,
                    minute: AppConstants.Notifications.defaultDailyReminderMinute
                )
                Loggers.app.info("notifications.daily_goal_enabled")
            } catch {
                if !restoringSaved { notificationsEnabled = false }
                showNotificationAlert(
                    message: L10n.localized("Unable to schedule notifications. Please try again.", comment: "Alert when scheduling notifications fails"),
                    offersSettings: false
                )
                Loggers.app.error("notifications.daily_goal_failed", metadata: ["error": error.localizedDescription])
            }
        } else {
            notificationService.cancelDailyGoalReminder()
            Loggers.app.info("notifications.daily_goal_disabled")
        }
    }

    private func updateSmartReminders(enabled: Bool) async {
        guard enabled == smartRemindersEnabled else { return }
        smartRemindersSuspended = false
        smartReminderUpdateGeneration &+= 1
        let updateGeneration = smartReminderUpdateGeneration
        isUpdatingSmartReminders = true
        defer {
            if smartReminderUpdateGeneration == updateGeneration {
                isUpdatingSmartReminders = false
            }
        }

        guard !enabled || aiService.availability.isAvailable else {
            smartRemindersSuspended = true
            if case .unavailable(let reason) = aiService.availability {
                showNotificationAlert(message: reason.userFacingMessage, offersSettings: false)
            }
            return
        }

        if enabled {
            let result = await SettingsSideEffects.scheduleSmartReminderIfCurrent(
                isCurrent: { smartReminderUpdateGeneration == updateGeneration },
                isEnabled: { smartRemindersEnabled },
                aiAvailability: { aiService.availability },
                ensureAuthorization: { await ensureNotificationAuthorization() },
                scheduleReminder: {
                    await smartNotificationService.scheduleMotivationalReminder(
                        at: AppConstants.Notifications.defaultSmartReminderHour,
                        minute: AppConstants.Notifications.defaultSmartReminderMinute
                    )
                },
                cancelReminders: { smartNotificationService.cancelAllSmartNotifications() }
            )

            switch result {
            case .scheduled:
                Loggers.ai.info("notifications.smart_enabled")
            case .stale:
                if smartReminderUpdateGeneration == updateGeneration,
                   smartRemindersEnabled, !aiService.availability.isAvailable {
                    smartRemindersSuspended = true
                }
            case .authorizationDenied:
                smartNotificationService.cancelAllSmartNotifications()
                smartRemindersEnabled = false
            case .scheduleFailed:
                smartNotificationService.cancelAllSmartNotifications()
                smartRemindersEnabled = false
                showNotificationAlert(
                    message: L10n.localized("Unable to schedule notifications. Please try again.", comment: "Alert when scheduling notifications fails"),
                    offersSettings: false
                )
            }
        } else {
            smartNotificationService.cancelAllSmartNotifications()
            Loggers.ai.info("notifications.smart_disabled")
        }
    }

    private func resumeSavedSmartReminder() async {
        await smartNotificationService.resumeSuspendedReminderIfNeeded(isNotificationAuthorized: {
            await notificationService.authorizationStatus().allowsDelivery
        })
    }

    private func enforceSmartReminderAccessIfNeeded() async {
        switch SettingsSideEffects.smartReminderAccessDecision(
            isEnabled: smartRemindersEnabled,
            aiAvailability: aiService.availability
        ) {
        case .keep:
            // Recovery only: a reminder that is already scheduled is left alone, so opening Settings does
            // not regenerate it with the model. Nobody asked for this, so it never prompts or alerts.
            await resumeSavedSmartReminder()
        case .disableUnavailableAI:
            // Suspend rather than erase: unavailability is often transient (the model can still be
            // downloading), and only the user clears the preference.
            smartReminderUpdateGeneration &+= 1
            smartNotificationService.cancelAllSmartNotifications()
            smartRemindersSuspended = true
            isUpdatingSmartReminders = false
            Loggers.ai.info("notifications.smart_suspended", metadata: ["reason": "ai_unavailable"])
        }
    }

    private func ensureNotificationAuthorization() async -> Bool {
        let status = await notificationService.authorizationStatus()
        notificationStatus = status

        switch status {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined:
            do {
                let granted = try await notificationService.requestAuthorization()
                let updatedStatus = await notificationService.authorizationStatus()
                notificationStatus = updatedStatus
                if granted {
                    return true
                }
            } catch {
                showNotificationAlert(
                    message: L10n.localized("Unable to request notification permissions.", comment: "Alert when notification permission request fails"),
                    offersSettings: false
                )
                return false
            }
            showNotificationAlert(
                message: L10n.localized("Notifications are disabled. Enable them in Settings.", comment: "Alert message when notifications are denied"),
                offersSettings: true
            )
            return false
        case .denied:
            showNotificationAlert(
                message: L10n.localized("Notifications are disabled. Enable them in Settings.", comment: "Alert message when notifications are denied"),
                offersSettings: true
            )
            return false
        @unknown default:
            return false
        }
    }

    private func showNotificationAlert(message: String, offersSettings: Bool) {
        notificationAlertMessage = message
        notificationAlertOffersSettings = offersSettings
        showNotificationAlert = true
    }

    private func openNotificationSettings() {
        guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

/// One choice in a single-selection settings list: symbol, title, optional detail and a checkmark.
private struct SelectableSettingsRow: View {
    let symbol: String
    let title: String
    var detail: String?
    let isSelected: Bool
    let action: () -> Void
    @ScaledMetric(relativeTo: .title2) private var symbolWidth = DesignTokens.IconSize.md

    var body: some View {
        Button(action: action) {
            HStack {
                // The symbol and its column stop growing at the first accessibility size, so the
                // glyph never runs into the title and the text keeps most of the row.
                Image(systemName: symbol)
                    .font(DesignTokens.Typography.title2)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .foregroundStyle(isSelected ? DesignTokens.Colors.accent : DesignTokens.Colors.textSecondary)
                    .frame(width: min(symbolWidth, 48))
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Text(title)
                        .foregroundStyle(DesignTokens.Colors.textPrimary)
                    if let detail {
                        Text(detail)
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(DesignTokens.Colors.textSecondary)
                    }
                }
                Spacer()
                // Always laid out: the detail text keeps its line breaks when the choice changes.
                Image(systemName: "checkmark")
                    .foregroundStyle(DesignTokens.Colors.accent)
                    .fontWeight(.semibold)
                    .opacity(isSelected ? 1 : 0)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(detail ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct GoalEditorSheet: View {
    let initialGoal: Int
    let unitName: String
    let onSave: (Int) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var tempGoal: Double
    @State private var isSaving = false
    @State private var showSaveError = false
    @ScaledMetric(relativeTo: .largeTitle) private var goalValueFontSize = DesignTokens.FontSize.xl

    private var boundedGoalValueFontSize: CGFloat {
        min(max(goalValueFontSize, DesignTokens.FontSize.xl), DesignTokens.FontSize.xxl)
    }

    init(initialGoal: Int, unitName: String, onSave: @escaping (Int) async -> Bool) {
        self.initialGoal = initialGoal
        self.unitName = unitName
        self.onSave = onSave
        _tempGoal = State(initialValue: Double(initialGoal))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DesignTokens.Spacing.xl) {
                    Spacer(minLength: DesignTokens.Spacing.sm)

                    VStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(Int(tempGoal).formattedSteps)
                            .font(.system(size: boundedGoalValueFontSize, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .contentTransition(.numericText(value: tempGoal))
                            .accessibilityIdentifier(A11yID.GoalEditor.value)

                        Text(
                            Localization.format(
                                "%@ per day",
                                comment: "Label in goal editor showing unit per day",
                                unitName
                            )
                        )
                        .font(DesignTokens.Typography.subheadline.weight(.medium))
                        .foregroundStyle(DesignTokens.Colors.textSecondary)
                    }

                    VStack(spacing: DesignTokens.Spacing.md) {
                        VStack(spacing: DesignTokens.Spacing.sm) {
                            HStack(spacing: DesignTokens.Spacing.sm) {
                                goalPresetButtons(OnboardingGoalPreset.values.prefix(2))
                            }
                            HStack(spacing: DesignTokens.Spacing.sm) {
                                goalPresetButtons(OnboardingGoalPreset.values.suffix(2))
                            }
                        }
                        .glassContainer(spacing: DesignTokens.Spacing.sm)

                        Slider(value: $tempGoal, in: 1000...30000, step: 500)
                            .tint(DesignTokens.Colors.accent)
                            .accessibilityIdentifier(A11yID.GoalEditor.slider)
                            .accessibilityLabel(
                                Localization.format(
                                    "Daily %@ goal",
                                    comment: "Accessibility label for daily goal slider with unit",
                                    unitName
                                )
                            )
                            .accessibilityValue(
                                Localization.format(
                                    "%@ %@",
                                    comment: "Accessibility value showing current goal and unit",
                                    Int(tempGoal).formattedSteps,
                                    unitName
                                )
                            )
                    }
                    .padding(DesignTokens.Spacing.mdPlus)
                    .calmCard(cornerRadius: DesignTokens.CornerRadius.xl)
                    .padding(.horizontal, DesignTokens.Spacing.mdPlus)

                    Spacer(minLength: DesignTokens.Spacing.sm)
                }
                .padding(.vertical, DesignTokens.Spacing.md)
            }
            .background(AmbientZenithBackground())
            .navigationTitle(L10n.localized("Daily Goal", comment: "Goal editor navigation title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.localized("Cancel", comment: "Button to cancel action")) {
                        dismiss()
                    }
                    .accessibilityIdentifier("goal_editor_cancel_button")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.localized("Save", comment: "Button to save changes")) {
                        Task { @MainActor in
                            isSaving = true
                            let didSave = await onSave(Int(tempGoal))
                            isSaving = false
                            if didSave {
                                HapticService.shared.confirm()
                                dismiss()
                            } else {
                                HapticService.shared.error()
                                showSaveError = true
                            }
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(isSaving)
                    .accessibilityIdentifier(A11yID.GoalEditor.saveButton)
                }
            }
            .alert(
                L10n.localized(
                    "Unable to save goal. Please try again.",
                    comment: "Goal editor save failure alert title"
                ),
                isPresented: $showSaveError
            ) {
                Button(L10n.localized("OK", comment: "Dismiss alert button"), role: .cancel) {}
            }
        }
    }

    private func goalPresetButtons(_ values: ArraySlice<Int>) -> some View {
        ForEach(values, id: \.self) { value in
            let isSelected = Int(tempGoal) == value
            Button {
                HapticService.shared.tap()
                tempGoal = Double(value)
            } label: {
                Text(value.formattedSteps)
                    .font(DesignTokens.Typography.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? DesignTokens.Colors.onAccent : DesignTokens.Colors.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, minHeight: DesignTokens.TouchTarget.minimum)
                    .padding(.horizontal, DesignTokens.Spacing.xs)
                    .selectableGlassCapsule(isSelected: isSelected)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }
}

#Preview {
    @MainActor in
    let persistence = PersistenceController.shared
    let goalService = GoalService(persistence: persistence)
    let streakCalculator = StreakCalculator(stepAggregator: StepDataAggregator(), goalService: goalService)
    let badgeService = BadgeService(persistence: persistence)
    let demoModeStore = DemoModeStore()
    let healthAuthorization = HealthKitAuthorization()
    let fmService = FoundationModelsService()
    let demoHealthService = HealthKitServiceFallback(demoModeStore: demoModeStore)
    let modelContext = persistence.container.mainContext
    return SettingsView()
        .environment(StepTrackingService(
            healthKitService: HealthKitService(),
            motionService: MotionService(),
            healthAuthorization: healthAuthorization,
            goalService: goalService,
            badgeService: badgeService,
            dataStore: SharedDataStore(),
            streakCalculator: streakCalculator
        ))
        .environment(healthAuthorization)
        .environment(demoModeStore)
        // SettingsView reads six more services from the environment. Without them the
        // preview crashes at runtime even though it builds successfully.
        .environment(HealthKitSyncService(
            healthKitService: demoHealthService,
            modelContext: modelContext,
            goalService: goalService
        ))
        .environment(NotificationService())
        .environment(SmartNotificationService(
            foundationModelsService: fmService,
            healthKitService: demoHealthService,
            goalService: goalService
        ))
        .environment(fmService)
}

#Preview("Goal Editor") {
    GoalEditorSheet(initialGoal: 10000, unitName: ActivityTrackingMode.steps.unitName) { _ in true }
}

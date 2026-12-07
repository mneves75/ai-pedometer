import Charts
import SwiftUI

struct HistoryView: View {
    @AppStorage(AppConstants.UserDefaultsKeys.activityTrackingMode) private var activityModeRaw = ActivityTrackingMode.steps.rawValue
    @AppStorage(AppConstants.UserDefaultsKeys.healthKitSyncEnabled) private var healthKitSyncEnabled = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(StepTrackingService.self) private var trackingService
    @Environment(InsightService.self) private var insightService
    @Environment(FoundationModelsService.self) private var foundationModelsService
    @Environment(HealthKitAuthorization.self) private var healthAuthorization
    @State private var animateChart = false
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var weeklyAnalysis: WeeklyTrendAnalysis?
    @State private var isLoadingAnalysis = false
    @State private var loadGeneration = 0
    @State private var showHealthHelp = false
    @State private var selectedSummaryID: Date?

    private struct LoadTrigger: Hashable {
        let syncEnabled: Bool
        let activityModeRaw: String
        let aiAvailable: Bool
    }

    private var activityMode: ActivityTrackingMode {
        ActivityTrackingMode(rawValue: activityModeRaw) ?? .steps
    }

    var body: some View {
        mainContent
            .sheet(isPresented: $showHealthHelp) {
                HealthAccessHelpSheet()
            }
            .uiTestMarker(A11yID.History.marker)
            .uiTestMarker(A11yID.History.todaySteps(trackingService.todaySteps))
            .uiTestMarker(A11yID.History.syncEnabled(healthKitSyncEnabled))
            .background {
                AmbientZenithBackground()
            }
            .navigationTitle(L10n.localized("History", comment: "History screen title"))
            .navigationBarTitleDisplayMode(.large)
            .onAppear {
                withAnimation(reduceMotion ? nil : DesignTokens.Animation.smooth.delay(0.1)) {
                    animateChart = true
                }
            }
            .task(id: LoadTrigger(
                syncEnabled: healthKitSyncEnabled,
                activityModeRaw: activityModeRaw,
                aiAvailable: foundationModelsService.availability.isAvailable
            )) {
                await loadData(forceRefreshAnalysis: false)
            }
            .refreshable {
                await loadData(forceRefreshAnalysis: true)
            }
    }

    private func loadData(forceRefreshAnalysis: Bool = false) async {
        loadGeneration &+= 1
        let generation = loadGeneration
        let isCurrent: @MainActor () -> Bool = { loadGeneration == generation }
        isLoading = true
        loadError = nil
        resetWeeklyAnalysis()
        guard healthKitSyncEnabled else {
            isLoading = false
            return
        }
        await HistoryAnalysisGate.load(
            isCurrent: isCurrent,
            refreshSummaries: {
                let result = await trackingService.refreshWeeklySummaries()
                if case .failure(let error) = result {
                    return error.localizedDescription
                }
                return nil
            },
            finishLoading: { error in
                isLoading = false
                loadError = error
            },
            shouldLoadAnalysis: { error in
                HistoryAnalysisGate.shouldLoadWeeklyAnalysis(
                    syncEnabled: healthKitSyncEnabled,
                    loadError: error,
                    summaries: trackingService.weeklySummaries
                )
            },
            loadAnalysis: {
                await loadWeeklyAnalysis(forceRefresh: forceRefreshAnalysis, isCurrent: isCurrent)
            }
        )
    }

    private func loadWeeklyAnalysis(forceRefresh: Bool, isCurrent: @escaping @MainActor () -> Bool) async {
        guard foundationModelsService.availability.isAvailable else { return }

        isLoadingAnalysis = true

        let analysis: WeeklyTrendAnalysis
        do {
            analysis = try await insightService.generateWeeklyAnalysis(forceRefresh: forceRefresh)
        } catch {
            analysis = weeklyAnalysisEmergencyFallback
            Loggers.ai.warning("ai.weekly_analysis_history_emergency_fallback", metadata: [
                "error": error.logDescription
            ])
        }

        guard isCurrent() else { return }
        weeklyAnalysis = analysis
        isLoadingAnalysis = false
    }

    private func resetWeeklyAnalysis() {
        weeklyAnalysis = nil
        isLoadingAnalysis = false
    }

    private var weeklyAnalysisEmergencyFallback: WeeklyTrendAnalysis {
        WeeklyTrendAnalysis(
            summary: L10n.localized(
                "No Activity Data",
                comment: "Weekly trend summary when no data is available"
            ),
            trend: .stable,
            observation: L10n.localized(
                "Start walking to see your activity history here. Make sure Health access is enabled in Settings.",
                comment: "Weekly trend observation when no data is available"
            ),
            recommendation: L10n.localized(
                "Enable HealthKit Sync in Settings to see your activity history.",
                comment: "Weekly trend recommendation when no data is available"
            )
        )
    }

    @ViewBuilder
    private var mainContent: some View {
        if !healthKitSyncEnabled {
            syncDisabledState
        } else if healthAuthorization.status == .shouldRequest {
            healthPermissionState
        } else if isLoading {
            loadingState
        } else if let error = loadError {
            errorState(message: error)
        } else if shouldShowHealthTroubleshootingState {
            healthTroubleshootingState
        } else if trackingService.weeklySummaries.isEmpty {
            emptyState
        } else {
            scrollContent
        }
    }

    private var loadingState: some View {
        ScrollView {
            VStack(spacing: DesignTokens.Spacing.lg) {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                        Text(L10n.localized("Daily Average", comment: "History chart headline for 7-day daily average"))
                            .font(DesignTokens.Typography.footnote.weight(.medium))
                            .foregroundStyle(DesignTokens.Colors.textSecondary)

                        Text(8420.formattedSteps)
                            .font(.system(.largeTitle, design: .rounded, weight: .bold))
                            .monospacedDigit()
                            .redacted(reason: .placeholder)
                    }

                    RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.md, style: .continuous)
                        .fill(DesignTokens.Colors.textQuaternary.opacity(0.35))
                        .frame(height: DesignTokens.Sizing.chartHeight)
                }
                .padding(DesignTokens.Spacing.mdPlus)
                .calmCard()

                VStack(spacing: DesignTokens.Spacing.none) {
                    ForEach(0..<5, id: \.self) { index in
                        HStack(spacing: DesignTokens.Spacing.md) {
                            Circle()
                                .fill(DesignTokens.Colors.textQuaternary.opacity(0.45))
                                .frame(width: 18, height: 18)

                            RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.xs, style: .continuous)
                                .fill(DesignTokens.Colors.textQuaternary.opacity(0.4))
                                .frame(width: 110, height: 16)

                            Spacer()

                            RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.xs, style: .continuous)
                                .fill(DesignTokens.Colors.textQuaternary.opacity(0.4))
                                .frame(width: 72, height: 16)
                        }
                        .padding(.horizontal, DesignTokens.Spacing.mdPlus)
                        .padding(.vertical, DesignTokens.Spacing.md)

                        if index < 4 {
                            Divider()
                                .padding(.leading, DesignTokens.Spacing.mdPlus)
                        }
                    }
                }
                .calmCard()
            }
            .padding(.horizontal, DesignTokens.Spacing.mdPlus)
            .padding(.top, DesignTokens.Spacing.sm)
        }
        .tabBarAwareScrollContentBottomInset()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.localized("Loading history...", comment: "Loading indicator text"))
    }

    private func errorState(message: String) -> some View {
        ContentUnavailableView {
            Label {
                Text(L10n.localized("Unable to Load History", comment: "Error state title"))
            } icon: {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(DesignTokens.Colors.warning)
            }
        } description: {
            Text(message)
        } actions: {
            Button(L10n.localized("Try Again", comment: "Retry button"), action: retryLoad)
                .glassSecondaryButton()
        }
    }

    private func retryLoad() {
        Task { await loadData() }
    }

    private var emptyState: some View {
        ContentUnavailableView(
            L10n.localized("No Activity Data", comment: "Empty state title"),
            systemImage: "figure.walk",
            description: Text(L10n.localized("Start walking to see your activity history here. Make sure Health access is enabled in Settings.", comment: "Empty state description"))
        )
    }

    private var syncDisabledState: some View {
        ContentUnavailableView {
            Label {
                Text(L10n.localized("HealthKit Sync is Off", comment: "History empty state title when HealthKit sync disabled"))
                    .accessibilityIdentifier(A11yID.History.syncOffLabel)
            } icon: {
                Image(systemName: "heart.slash")
            }
        } description: {
            Text(L10n.localized("Enable HealthKit Sync in Settings to see your activity history.", comment: "History empty state description when HealthKit sync disabled"))
        }
        .accessibilityElement(children: .contain)
        .uiTestMarker(A11yID.History.syncOffView)
    }

    private var healthPermissionState: some View {
        ContentUnavailableView {
            Label(
                L10n.localized("Health Access Needed", comment: "History state title when HealthKit is not authorized"),
                systemImage: "heart.slash"
            )
        } description: {
            Text(permissionDescription)
        } actions: {
            Button(L10n.localized("Grant Access", comment: "Button to request Health access"), action: requestHealthAccess)
                .glassButton()
                .controlSize(.large)
        }
        .accessibilityElement(children: .contain)
        .uiTestMarker(A11yID.History.healthAccessNeededView)
    }

    private func requestHealthAccess() {
        Task {
            do {
                try await healthAuthorization.requestAuthorization()
            } catch {
                Loggers.health.warning("history.healthkit_request_failed", metadata: [
                    "error": error.localizedDescription
                ])
            }
            await healthAuthorization.refreshStatus()
            await loadData()
        }
    }

    private var shouldShowHealthTroubleshootingState: Bool {
        guard activityMode == .steps else { return false }
        guard trackingService.isUsingMotionFallback else { return false }
        guard trackingService.todaySteps > 0 else { return false }
        return trackingService.weeklySummaries.allSatisfy { $0.steps == 0 }
    }

    private var healthTroubleshootingState: some View {
        ContentUnavailableView {
            Label(
                L10n.localized("Health Access Needed", comment: "History troubleshooting title when Health data is missing"),
                systemImage: "heart.slash"
            )
        } description: {
            Text(
                L10n.localized(
                    "Your steps are available via Motion & Fitness, but Health history isn't loading. Enable Health access in Settings to show Apple Watch and history data.",
                    comment: "History troubleshooting description when using Motion fallback and HealthKit history is empty"
                )
            )
        } actions: {
            Button(L10n.localized("How to enable", comment: "Button to open Health access instructions")) {
                showHealthHelp = true
            }
            .glassButton()
            .controlSize(.large)
        }
        .accessibilityElement(children: .contain)
    }

    private var permissionDescription: String {
        switch healthAuthorization.status {
        case .shouldRequest:
            return L10n.localized("To show your history, we need permission to read your activity data from Health.", comment: "History permission description before requesting")
        case .requested:
            return L10n.localized("Health access was already requested. If data isn't showing, enable it in Settings.", comment: "History permission description after requesting")
        case .unavailable:
            return L10n.localized("Health data is not available on this device.", comment: "History permission description when HealthKit unavailable")
        }
    }

    private var scrollContent: some View {
        ScrollView {
            VStack(spacing: DesignTokens.Spacing.lg) {
                weeklySummaryCard
                dailyBreakdownCard
                aiTrendCard
            }
            .padding(.horizontal, DesignTokens.Spacing.mdPlus)
            .padding(.top, DesignTokens.Spacing.sm)
        }
        .tabBarAwareScrollContentBottomInset()
    }

    @ViewBuilder
    private var aiTrendCard: some View {
        if foundationModelsService.availability.isAvailable {
            WeeklyTrendCard(
                analysis: weeklyAnalysis,
                isLoading: isLoadingAnalysis,
                error: nil,
                onRetry: {
                    let generation = loadGeneration
                    Task {
                        await loadWeeklyAnalysis(forceRefresh: true, isCurrent: { loadGeneration == generation })
                    }
                }
            )
        } else if case .unavailable(let reason) = foundationModelsService.availability {
            AIAvailabilityBanner(reason: reason)
        }
    }

    private var weeklySummaryCard: some View {
        let summaries = trackingService.weeklySummaries
        let selectedSummary = summaries.first { $0.date == selectedSummaryID }
        let average = summaries.isEmpty ? 0 : summaries.reduce(0) { $0 + $1.steps } / summaries.count
        let goalMetCount = summaries.count(where: \.goalMet)
        let headlineValue = selectedSummary?.steps ?? average
        let headlineSubtitle = selectedSummary?.dateString
            ?? L10n.localized("Daily Average", comment: "History chart headline for 7-day daily average")

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Text(headlineSubtitle)
                        .font(DesignTokens.Typography.footnote.weight(.medium))
                        .foregroundStyle(DesignTokens.Colors.textSecondary)

                    HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.xs) {
                        Text(headlineValue.formattedSteps)
                            .font(.system(.largeTitle, design: .rounded, weight: .bold))
                            .monospacedDigit()
                            .contentTransition(.numericText())

                        Text(activityMode.unitName)
                            .font(DesignTokens.Typography.subheadline)
                            .foregroundStyle(DesignTokens.Colors.textSecondary)
                    }
                }

                Spacer()

                HStack(spacing: DesignTokens.Spacing.xs) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(DesignTokens.Colors.success)
                        .accessibilityHidden(true)
                    Text("\(goalMetCount)/\(summaries.count)")
                        .font(DesignTokens.Typography.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(DesignTokens.Colors.textPrimary)
                }
                .padding(.horizontal, DesignTokens.Spacing.smPlus)
                .padding(.vertical, DesignTokens.Spacing.xsPlus)
                .background(DesignTokens.Colors.success.opacity(0.12), in: Capsule())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    Localization.format(
                        "%lld of %lld",
                        comment: "Days goal met out of total days",
                        Int64(goalMetCount),
                        Int64(summaries.count)
                    )
                )
            }

            barChart
        }
        .padding(DesignTokens.Spacing.mdPlus)
        .calmCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            Localization.format(
                "Weekly %@ summary chart",
                comment: "Accessibility label for weekly summary chart, with unit name",
                activityMode.unitName
            )
        )
    }

    private var barChart: some View {
        let summaries = trackingService.weeklySummaries
        let goalReference = summaries.last?.goal ?? trackingService.currentGoal
        let maxSteps = max(summaries.maxStepsValue, goalReference, 1)

        return Chart {
            ForEach(summaries) { summary in
                let isSelected = selectedSummaryID == summary.date
                let hasSelection = selectedSummaryID != nil
                BarMark(
                    x: .value(L10n.localized("Date", comment: "Chart axis label"), summary.date, unit: .day),
                    y: .value(activityMode.unitName, animateChart ? summary.steps : 0),
                    width: .ratio(0.52)
                )
                .foregroundStyle(
                    summary.goalMet
                        ? AnyShapeStyle(LinearGradient(
                            colors: [DesignTokens.Colors.accent, DesignTokens.Colors.mint],
                            startPoint: .bottom,
                            endPoint: .top
                        ))
                        : AnyShapeStyle(LinearGradient(
                            colors: [DesignTokens.Colors.accentSoft, DesignTokens.Colors.accentMuted],
                            startPoint: .bottom,
                            endPoint: .top
                        ))
                )
                .opacity(!hasSelection || isSelected ? 1.0 : 0.45)
                .cornerRadius(DesignTokens.CornerRadius.xs)
                .accessibilityHidden(true)
            }

            if goalReference > 0 {
                RuleMark(y: .value(L10n.localized("Goal", comment: "Chart goal line label"), goalReference))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundStyle(DesignTokens.Colors.borderMuted)
                    .accessibilityHidden(true)
            }
        }
        .chartYScale(domain: 0...maxSteps)
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { _ in
                AxisValueLabel(format: .dateTime.weekday(.abbreviated), centered: true)
                    .font(DesignTokens.Typography.caption2)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let plotFrame = proxy.plotFrame, !summaries.isEmpty {
                    let plotRect = geometry[plotFrame]
                    HStack(spacing: 0) {
                        ForEach(summaries) { summary in
                            let isSelected = selectedSummaryID == summary.date
                            Button {
                                HapticService.shared.selection()
                                withAnimation(reduceMotion ? nil : DesignTokens.Animation.snappy) {
                                    selectedSummaryID = isSelected ? nil : summary.date
                                }
                            } label: {
                                Color.clear
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .accessibilityLabel(summary.dayName)
                            .accessibilityValue(
                                "\(summary.steps.formattedSteps) \(activityMode.unitName), \(summary.goalMet ? L10n.localized("goal met") : L10n.localized("goal not met"))"
                            )
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .frame(width: plotRect.width, height: plotRect.height)
                    .position(x: plotRect.midX, y: plotRect.midY)
                }
            }
        }
        .frame(height: DesignTokens.Sizing.chartHeight)
        .motionAwareAnimation(DesignTokens.Animation.smooth, value: animateChart)
    }

    private var dailyBreakdownCard: some View {
        let sorted = trackingService.weeklySummaries.sortedByDateDescending
        return VStack(spacing: DesignTokens.Spacing.none) {
            ForEach(Array(sorted.enumerated()), id: \.element.id) { index, summary in
                HistoryRow(summary: summary, activityMode: activityMode)
                if index < sorted.count - 1 {
                    Divider()
                        .padding(.leading, DesignTokens.Spacing.mdPlus)
                }
            }
        }
        .calmCard()
    }
}

struct HistoryRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let summary: DailyStepSummary
    let activityMode: ActivityTrackingMode

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    HStack(spacing: DesignTokens.Spacing.sm) {
                        GoalStatusIndicator(met: summary.goalMet)
                        dateText
                    }
                    stepCountRow
                        .padding(.leading, DesignTokens.Spacing.lg)
                }
            } else {
                HStack(spacing: DesignTokens.Spacing.md) {
                    GoalStatusIndicator(met: summary.goalMet)
                    dateText
                    Spacer()
                    stepCountRow
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, DesignTokens.Spacing.mdPlus)
        .padding(.vertical, DesignTokens.Spacing.md)
        .accessibleCard(
            label: "\(summary.dateString), \(summary.steps.formattedSteps) \(activityMode.unitName)",
            hint: summary.goalMet ? L10n.localized("Goal achieved") : L10n.localized("Goal not achieved")
        )
    }

    private var dateText: some View {
        Text(summary.dateString)
            .font(DesignTokens.Typography.body.weight(.medium))
            .foregroundStyle(DesignTokens.Colors.textPrimary)
    }

    private var stepCountRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.xxs) {
            Text(summary.steps.formattedSteps)
                .font(DesignTokens.Typography.headline.monospacedDigit())
                .foregroundStyle(DesignTokens.Colors.textPrimary)
                .contentTransition(.numericText())
            Text(activityMode.unitName)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(DesignTokens.Colors.textSecondary)
        }
    }
}

/// Quiet, accessible goal status dot/check. Hides the SF Symbol from VoiceOver so
/// `xmark.circle.fill` never leaks as "Close"/"Fechar"; the row's card hint speaks the status.
struct GoalStatusIndicator: View {
    let met: Bool

    var body: some View {
        Image(systemName: met ? "checkmark.circle.fill" : "circle")
            .font(DesignTokens.Typography.callout.weight(.semibold))
            .foregroundStyle(met ? DesignTokens.Colors.success : DesignTokens.Colors.borderMuted)
            .accessibilityHidden(true)
    }
}

#Preview {
    @MainActor in
    let demoModeStore = DemoModeStore()
    let healthKitService = HealthKitServiceFallback(demoModeStore: demoModeStore)
    let healthAuthorization = HealthKitAuthorization()
    let persistence = PersistenceController.shared
    let goalService = GoalService(persistence: persistence)
    let streakCalculator = StreakCalculator(stepAggregator: StepDataAggregator(), goalService: goalService)
    let badgeService = BadgeService(persistence: persistence)
    let foundationModelsService = FoundationModelsService()
    let insightService = InsightService(
        foundationModelsService: foundationModelsService,
        healthKitService: healthKitService,
        goalService: goalService,
        dataStore: SharedDataStore()
    )
    NavigationStack {
        HistoryView()
    }
    .environment(StepTrackingService(
        healthKitService: healthKitService,
        motionService: MotionService(),
        healthAuthorization: healthAuthorization,
        goalService: goalService,
        badgeService: badgeService,
        dataStore: SharedDataStore(),
        streakCalculator: streakCalculator
    ))
    .environment(healthAuthorization)
    .environment(insightService)
    .environment(foundationModelsService)
    .environment(demoModeStore)
}

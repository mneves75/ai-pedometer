import SwiftUI
import SwiftData

struct TrainingPlansView: View {
    @AppStorage(AppConstants.UserDefaultsKeys.activityTrackingMode) private var activityModeRaw = ActivityTrackingMode.steps.rawValue
    @Environment(TrainingPlanService.self) private var planService
    @Environment(FoundationModelsService.self) private var aiService

    @Query(
        filter: #Predicate<TrainingPlanRecord> { $0.deletedAt == nil },
        sort: \TrainingPlanRecord.createdAt,
        order: .reverse
    ) private var plans: [TrainingPlanRecord]

    @State private var showingCreateSheet = false
    
    private var activityMode: ActivityTrackingMode {
        ActivityTrackingMode(rawValue: activityModeRaw) ?? .steps
    }

    var body: some View {
        ZStack {
            AmbientZenithBackground()
            content
        }
        .uiTestMarker(A11yID.TrainingPlans.marker)
        .navigationTitle(L10n.localized("Training Plans", comment: "Training plans navigation title"))
        .toolbar {
            if canCreatePlan {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingCreateSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityIdentifier(A11yID.TrainingPlans.createButton)
                    .accessibilityLabel(L10n.localized("Create Plan", comment: "Accessibility label for create plan button"))
                }
            }
        }
        .sheet(isPresented: $showingCreateSheet) {
            CreatePlanSheet()
                .environment(planService)
        }
    }

    @ViewBuilder
    private var content: some View {
        if !plans.isEmpty {
            plansList
        } else if case .unavailable(let reason) = aiService.availability {
            unavailableView(reason: reason)
        } else {
            emptyStateView
        }
    }

    private func unavailableView(reason: AIUnavailabilityReason) -> some View {
        VStack(spacing: DesignTokens.Spacing.lg) {
            AIUnavailableStateView(reason: reason)
            AIDisclaimerText()
                .padding(.horizontal, DesignTokens.Spacing.md)
        }
        .padding(.horizontal, DesignTokens.Spacing.md)
        .scrollsWhenTooTall()
    }

    private var emptyStateView: some View {
        VStack(spacing: DesignTokens.Spacing.md) {
            ContentUnavailableView {
                Label(L10n.localized("No Training Plans", comment: "Empty state title for training plans"), systemImage: "figure.walk.motion")
            } description: {
                Text(L10n.localized("Create your first AI-powered training plan to start your fitness journey.", comment: "Empty state description for training plans"))
            } actions: {
                if canCreatePlan {
                    Button {
                        showingCreateSheet = true
                    } label: {
                        Text(L10n.localized("Create Plan", comment: "Empty state button to create plan"))
                    }
                    .glassButton()
                    .accessibilityIdentifier(A11yID.TrainingPlans.createButton)
                }
            }

            AIDisclaimerText()
                .padding(.horizontal, DesignTokens.Spacing.md)
        }
        .scrollsWhenTooTall()
    }

    private var plansList: some View {
        List {
            Section {
                ForEach(plans) { plan in
                    NavigationLink {
                        PlanDetailView(plan: plan, unitName: activityMode.unitName)
                    } label: {
                        PlanRowView(plan: plan, unitName: activityMode.unitName)
                    }
                }
                .onDelete(perform: deletePlans)
            } footer: {
                AIDisclaimerText()
                    .padding(.vertical, DesignTokens.Spacing.xs)
            }
        }
        .scrollContentBackground(.hidden)
    }

    private func deletePlans(at offsets: IndexSet) {
        for index in offsets {
            planService.deletePlan(plans[index])
        }
    }

    private var canCreatePlan: Bool {
        aiService.availability.isAvailable
    }
}

struct PlanRowView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let plan: TrainingPlanRecord
    let unitName: String

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(alignment: .firstTextBaseline) {
                Text(plan.name)
                    .font(DesignTokens.Typography.headline)

                Spacer(minLength: DesignTokens.Spacing.sm)

                // A long plan name wraps; the status never does.
                statusBadge
                    .fixedSize()
            }

            Text(plan.planDescription)
                .font(DesignTokens.Typography.subheadline)
                .foregroundStyle(DesignTokens.Colors.textSecondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)

            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                        planMetaItems
                    }
                } else {
                    HStack(spacing: DesignTokens.Spacing.md) {
                        planMetaItems
                    }
                }
            }
            .font(DesignTokens.Typography.caption.monospacedDigit())
            .foregroundStyle(DesignTokens.Colors.textSecondary)
        }
        .padding(.vertical, DesignTokens.Spacing.xs)
    }

    @ViewBuilder
    private var planMetaItems: some View {
        Label(
            Localization.format(
                "Week %lld",
                comment: "Training plan current week label",
                Int64(plan.currentWeek)
            ),
            systemImage: "calendar"
        )

        if let target = plan.currentWeekTarget {
            Label(
                Localization.format(
                    "%@ %@ per day",
                    comment: "Training plan daily target label with unit",
                    target.dailyStepTarget.formattedSteps,
                    unitName
                ),
                systemImage: "figure.walk"
            )
        }
    }

    private var statusBadge: some View {
        Text(plan.planStatus.localizedName)
            .font(DesignTokens.Typography.caption.weight(.medium))
            .padding(.horizontal, DesignTokens.Spacing.sm)
            .padding(.vertical, DesignTokens.Spacing.xxs)
            .background(statusColor.opacity(0.2), in: Capsule())
            .foregroundStyle(statusColor)
    }

    private var statusColor: Color {
        switch plan.planStatus {
        case .active: DesignTokens.Colors.success
        case .completed: DesignTokens.Colors.accent
        case .paused: DesignTokens.Colors.warning
        case .abandoned: DesignTokens.Colors.neutral
        }
    }
}

struct PlanDetailView: View {
    @Environment(TrainingPlanService.self) private var planService
    @Environment(\.dismiss) private var dismiss

    let plan: TrainingPlanRecord
    let unitName: String

    private static let startDateStyle = Date.FormatStyle.dateTime.month(.abbreviated).day().year()

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                    Text(plan.planDescription)
                        .font(DesignTokens.Typography.subheadline)

                    ProgressView(value: plan.progressPercentage)
                        .tint(DesignTokens.Colors.accent)

                    let started = Text(
                        Localization.format(
                            "Started: %@",
                            comment: "Training plan start date label",
                            plan.startDate.formatted(Self.startDateStyle)
                        )
                    )
                    let week = Text(
                        Localization.format(
                            "Week %lld of %lld",
                            comment: "Training plan week progress label",
                            Int64(plan.currentWeek),
                            Int64(plan.weeklyTargets.count)
                        )
                    )
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            started
                            Spacer(minLength: DesignTokens.Spacing.sm)
                            week
                        }
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                            started
                            week
                        }
                    }
                    .font(DesignTokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
                }
            }

            Section(L10n.localized("Weekly Targets", comment: "Training plan weekly targets section header")) {
                ForEach(plan.weeklyTargets.enumerated(), id: \.element.weekNumber) { index, target in
                    WeeklyTargetRow(
                        week: index + 1,
                        target: target,
                        isCurrent: index + 1 == plan.currentWeek,
                        unitName: unitName
                    )
                }
            }

            Section {
                if plan.planStatus == .active {
                    Button(L10n.localized("Pause Plan", comment: "Training plan pause button")) {
                        planService.pausePlan(plan)
                    }
                    .foregroundStyle(DesignTokens.Colors.warning)

                    Button(L10n.localized("Complete Plan", comment: "Training plan complete button")) {
                        planService.completePlan(plan)
                        dismiss()
                    }
                    .foregroundStyle(DesignTokens.Colors.success)
                } else if plan.planStatus == .paused {
                    Button(L10n.localized("Resume Plan", comment: "Training plan resume button")) {
                        planService.resumePlan(plan)
                    }
                    .foregroundStyle(DesignTokens.Colors.accent)
                }

                Button(L10n.localized("Delete Plan", comment: "Training plan delete button"), role: .destructive) {
                    planService.deletePlan(plan)
                    dismiss()
                }
            }

            Section {
                AIDisclaimerText()
            }
        }
        .navigationTitle(plan.name)
        .navigationBarTitleDisplayMode(.large)
    }
}

struct WeeklyTargetRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let week: Int
    let target: WeeklyTarget
    let isCurrent: Bool
    let unitName: String

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    weekTitleSection
                    targetDailyStepsSection
                }
            } else {
                HStack {
                    weekTitleSection
                    Spacer(minLength: DesignTokens.Spacing.sm)
                    targetDailyStepsSection
                        .fixedSize()
                }
            }
        }
        .padding(.vertical, DesignTokens.Spacing.xs)
        .listRowBackground(isCurrent ? DesignTokens.Colors.accentSoft : nil)
    }

    private var weekTitleSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            HStack {
                Text(
                    Localization.format(
                        "Week %lld",
                        comment: "Weekly target row week label",
                        Int64(week)
                    )
                )
                .font(DesignTokens.Typography.subheadline.weight(.medium).monospacedDigit())

                if isCurrent {
                    Text(L10n.localized("CURRENT", comment: "Current week badge"))
                        .font(DesignTokens.Typography.caption2.weight(.bold))
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, DesignTokens.Spacing.xxs)
                        .background(DesignTokens.Colors.accentMuted, in: Capsule())
                        .foregroundStyle(DesignTokens.Colors.accent)
                }
            }

            Text(target.focusTip)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(DesignTokens.Colors.textSecondary)
        }
    }

    private var targetDailyStepsSection: some View {
        VStack(alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing) {
            Text(target.dailyStepTarget.formattedSteps)
                .font(DesignTokens.Typography.headline.monospacedDigit())
            Text(
                Localization.format(
                    "%@ per day",
                    comment: "Weekly target unit per day label",
                    unitName
                )
            )
            .font(DesignTokens.Typography.caption2)
            .foregroundStyle(DesignTokens.Colors.textSecondary)
        }
    }
}

struct CreatePlanSheet: View {
    @Environment(TrainingPlanService.self) private var planService
    @Environment(\.dismiss) private var dismiss

    @State private var selectedGoal: TrainingGoalType = .reach10k
    @State private var selectedLevel: FitnessLevel = .beginner
    @State private var daysPerWeek: Int = 5
    @State private var isGenerating = false
    @State private var error: AIServiceError?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(L10n.localized("Goal", comment: "Training plan goal picker label"), selection: $selectedGoal) {
                        ForEach(TrainingGoalType.allCases, id: \.self) { goal in
                            VStack(alignment: .leading) {
                                Text(goal.displayName)
                                Text(goal.description)
                                    .font(DesignTokens.Typography.caption)
                                    .foregroundStyle(DesignTokens.Colors.textSecondary)
                            }
                            .tag(goal)
                        }
                    }
                    .pickerStyle(.inline)
                } header: {
                    Text(L10n.localized("What's your goal?", comment: "Training plan goal section header"))
                }

                Section {
                    Picker(L10n.localized("Fitness Level", comment: "Training plan fitness level picker label"), selection: $selectedLevel) {
                        ForEach(FitnessLevel.allCases, id: \.self) { level in
                            Text(level.displayName).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(selectedLevel.description)
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(DesignTokens.Colors.textSecondary)
                } header: {
                    Text(L10n.localized("Your fitness level", comment: "Training plan fitness level section header"))
                }

                Section {
                    Stepper(
                        Localization.format(
                            "Days per week: %lld",
                            comment: "Training plan days per week stepper",
                            Int64(daysPerWeek)
                        ),
                        value: $daysPerWeek,
                        in: 3...7
                    )
                } header: {
                    Text(L10n.localized("Availability", comment: "Training plan availability section header"))
                }

                if isGenerating {
                    Section {
                        HStack(spacing: DesignTokens.Spacing.sm) {
                            ProgressView()
                            Text(L10n.localized("Creating your personalized plan...", comment: "Training plan creation loading text"))
                                .font(DesignTokens.Typography.subheadline)
                                .foregroundStyle(DesignTokens.Colors.textSecondary)
                        }
                    }
                } else if let error {
                    Section {
                        Text(error.localizedDescription)
                            .foregroundStyle(DesignTokens.Colors.red)
                            .font(DesignTokens.Typography.subheadline)
                    }
                }

                Section {
                    AIDisclaimerText()
                }
            }
            .disabled(isGenerating)
            .navigationTitle(L10n.localized("Create Plan", comment: "Create plan navigation title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.localized("Cancel", comment: "Cancel button")) { dismiss() }
                        .disabled(isGenerating)
                }

                ToolbarItem(placement: .confirmationAction) {
                    if isGenerating {
                        ProgressView()
                    } else {
                        Button(L10n.localized("Create", comment: "Create button")) {
                            Task { await createPlan() }
                        }
                    }
                }
            }
            .interactiveDismissDisabled(isGenerating)
        }
    }

    private func createPlan() async {
        isGenerating = true
        error = nil

        do {
            _ = try await planService.generatePlan(
                goal: selectedGoal,
                level: selectedLevel,
                daysPerWeek: daysPerWeek
            )
            dismiss()
        } catch {
            self.error = error
        }

        isGenerating = false
    }
}

#Preview {
    @MainActor in
    let demoModeStore = DemoModeStore()
    let persistence = PersistenceController(inMemory: true)
    let fmService = FoundationModelsService()
    // TrainingPlansView reads `TrainingPlanService` and runs a SwiftData `@Query`; without the service and
    // a model container the preview crashes at runtime.
    NavigationStack {
        TrainingPlansView()
    }
    .environment(TrainingPlanService(
        foundationModelsService: fmService,
        healthKitService: HealthKitServiceFallback(demoModeStore: demoModeStore),
        goalService: GoalService(persistence: persistence),
        modelContext: persistence.container.mainContext
    ))
    .environment(demoModeStore)
    .environment(fmService)
    .modelContainer(persistence.container)
}

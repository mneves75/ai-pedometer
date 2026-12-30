import SwiftUI

struct ActiveWorkoutView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(WorkoutSessionController.self) private var workoutController
    @State private var showEndConfirmation = false
    @State private var showDiscardConfirmation = false
    @State private var errorQueue = ReplacingAlertQueue<WorkoutSessionError>()
    @ScaledMetric(relativeTo: .largeTitle) private var heroElapsedSize: CGFloat = 56
    @ScaledMetric(relativeTo: .title) private var heroStepsSize: CGFloat = 36

    var body: some View {
        ScrollView {
            VStack(spacing: DesignTokens.Spacing.xl) {
                heroCockpit
                metricsStrip

                if let targetSteps = workoutController.metrics?.targetSteps {
                    targetProgressSection(targetSteps: targetSteps)
                }
            }
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, DesignTokens.Spacing.mdPlus)
            .padding(.top, DesignTokens.Spacing.lg)
            .padding(.bottom, DesignTokens.Spacing.xl)
        }
        .accessibilityIdentifier(A11yID.ActiveWorkout.view)
        .background {
            AmbientZenithBackground(tint: statusTint)
        }
        .safeAreaInset(edge: .bottom) {
            actionButtons
                .actionProgress(workoutController.isTerminatingSession, status: L10n.localized("Updating workout...", comment: "Workout progress"), showsStatus: true)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, DesignTokens.Spacing.mdPlus)
                .padding(.top, DesignTokens.Spacing.sm)
                .padding(.bottom, DesignTokens.Spacing.md)
        }
        .navigationTitle(workoutTypeTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    showDiscardConfirmation = true
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel(L10n.localized("Discard Workout", comment: "Discard workout toolbar action"))
                .disabled(workoutController.isTerminatingSession)
                .confirmationDialog(
                    L10n.localized("Discard Workout", comment: "Confirmation dialog title for discarding workout"),
                    isPresented: $showDiscardConfirmation,
                    titleVisibility: .visible
                ) {
                    Button(L10n.localized("Discard Workout", comment: "Confirm discarding workout"), role: .destructive) {
                        Task { await workoutController.discardWorkout() }
                    }
                    .accessibilityIdentifier(A11yID.ActiveWorkout.confirmDiscardButton)
                } message: {
                    Text(L10n.localized("This will remove the workout and discard progress.", comment: "Message explaining that discarding removes progress"))
                }
            }
        }
        .onAppear {
            if let error = workoutController.lastError {
                errorQueue.enqueue(error)
            }
        }
        .onChange(of: workoutController.lastError) { _, newValue in
            if let newValue {
                errorQueue.enqueue(newValue)
            }
        }
        .alert(
            L10n.localized("Workout Error", comment: "Workout error alert title"),
            isPresented: Binding(
                get: { errorQueue.current != nil },
                set: { isPresented in
                    guard !isPresented else { return }
                    errorQueue.dismiss { dismissed in
                        if workoutController.lastError == dismissed {
                            workoutController.lastError = nil
                        }
                    }
                }
            ),
            presenting: errorQueue.current
        ) { _ in
            Button(L10n.localized("OK", comment: "Dismiss alert button"), role: .cancel) {}
        } message: { error in
            Text(error.localizedDescription)
        }
    }

    // MARK: - Hero Live Cockpit

    private var heroCockpit: some View {
        VStack(spacing: DesignTokens.Spacing.lg) {
            statusBadge

            ElapsedReadout(
                workoutController: workoutController,
                fontSize: min(heroElapsedSize, 74)
            )

            VStack(spacing: DesignTokens.Spacing.xxs) {
                Text(workoutController.metrics?.steps.formattedSteps ?? "0")
                    .font(.system(size: min(heroStepsSize, 48), weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(DesignTokens.Colors.accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)

                Text(L10n.localized("Steps", comment: "Workout metric title"))
                    .font(DesignTokens.Typography.footnote.weight(.medium))
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
            }
            .accessibleStatistic(
                title: L10n.localized("Steps", comment: "Workout metric title"),
                value: workoutController.metrics?.steps.formattedSteps ?? "0"
            )
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DesignTokens.Spacing.lg)
    }

    @ViewBuilder
    private var metricsStrip: some View {
        let metrics = workoutController.metrics
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: DesignTokens.Spacing.smPlus) {
                metricTiles(metrics)
            }
        } else {
            HStack(spacing: DesignTokens.Spacing.smPlus) {
                metricTiles(metrics)
            }
        }
    }

    @ViewBuilder
    private func metricTiles(_ metrics: WorkoutMetrics?) -> some View {
        metricTile(
            title: L10n.localized("Distance", comment: "Workout metric title"),
            value: metrics?.distance.formattedDistance() ?? 0.formattedDistance(),
            icon: "map.fill",
            tint: DesignTokens.Colors.blue
        )
        metricTile(
            title: L10n.localized("Calories", comment: "Workout metric title"),
            value: "\(metrics?.calories.formattedCalories() ?? "0") \(L10n.localized("kcal", comment: "Calories unit"))",
            icon: "flame.fill",
            tint: DesignTokens.Colors.orange
        )
    }

    private func metricTile(title: String, value: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            IconBadge(systemName: icon, tint: tint)

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                Text(value)
                    .font(DesignTokens.Typography.title3.bold().monospacedDigit())
                    .foregroundStyle(DesignTokens.Colors.textPrimary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .minimumScaleFactor(0.8)

                Text(title)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(DesignTokens.Spacing.md)
        .calmCard()
        .accessibleStatistic(title: title, value: value)
    }

    private func targetProgressSection(targetSteps: Int) -> some View {
        let progress = workoutController.metrics?.targetProgress ?? 0
        let currentSteps = workoutController.metrics?.steps ?? 0

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack {
                Text(L10n.localized("Target", comment: "Workout target label"))
                    .font(DesignTokens.Typography.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
                Spacer()
                Text("\(currentSteps.formattedSteps) / \(targetSteps.formattedSteps)")
                    .font(DesignTokens.Typography.subheadline.weight(.semibold).monospacedDigit())
            }

            ProgressView(value: progress)
                .tint(DesignTokens.Colors.accent)
                .accessibleProgress(
                    label: L10n.localized("Target progress", comment: "Accessibility label for target progress"),
                    value: progress
                )
        }
        .padding(DesignTokens.Spacing.mdPlus)
        .calmCard()
    }

    // MARK: - Floating Liquid Glass Action Controls

    private var actionButtons: some View {
        // Side by side until the labels stop fitting on one line; stacked at accessibility sizes,
        // where the bar also stops growing so it never covers the metrics it controls.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: DesignTokens.Spacing.sm))
            : AnyLayout(HStackLayout(spacing: DesignTokens.Spacing.md))
        return layout {
            Button(action: togglePause) {
                Label(pauseButtonTitle, systemImage: pauseButtonIcon)
                    .font(DesignTokens.Typography.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, DesignTokens.Spacing.xs)
            }
            .glassSecondaryButton()

            Button {
                showEndConfirmation = true
            } label: {
                Text(L10n.localized("End Workout", comment: "Button to end workout"))
                    .font(DesignTokens.Typography.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, DesignTokens.Spacing.xs)
            }
            .glassButton()
            .accessibilityIdentifier(A11yID.ActiveWorkout.endButton)
            .confirmationDialog(
                L10n.localized("End Workout", comment: "Confirmation dialog title for ending workout"),
                isPresented: $showEndConfirmation,
                titleVisibility: .visible
            ) {
                Button(L10n.localized("End Workout", comment: "Confirm ending workout"), role: .destructive) {
                    HapticService.shared.confirm()
                    Task { await workoutController.finishWorkout() }
                }
                .accessibilityIdentifier(A11yID.ActiveWorkout.confirmEndButton)
                Button(L10n.localized("Cancel", comment: "Cancel action"), role: .cancel) {}
            } message: {
                Text(L10n.localized("Ending will save the workout to your history.", comment: "Message explaining that ending saves the workout"))
            }
        }
        .disabled(workoutController.isTerminatingSession)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .controlSize(.large)
        .glassContainer(spacing: DesignTokens.Spacing.md)
    }

    private func togglePause() {
        switch workoutController.state {
        case .active:
            workoutController.pauseWorkout()
        case .paused:
            workoutController.resumeWorkout()
        default:
            return
        }
        HapticService.shared.tap()
    }

    private var statusSubtitle: String {
        switch workoutController.state {
        case .idle:
            L10n.localized("Ready", comment: "Workout idle status subtitle")
        case .preparing:
            L10n.localized("Starting", comment: "Workout preparing status subtitle")
        case .active:
            L10n.localized("In Progress", comment: "Workout status subtitle")
        case .paused:
            L10n.localized("Paused", comment: "Workout status subtitle")
        case .completed:
            L10n.localized("Completed", comment: "Workout completed status subtitle")
        case .failed:
            L10n.localized("Failed", comment: "Workout failed status subtitle")
        }
    }

    private var statusTint: Color {
        switch workoutController.state {
        case .idle:
            DesignTokens.Colors.textSecondary
        case .preparing:
            DesignTokens.Colors.accent
        case .active:
            DesignTokens.Colors.success
        case .paused:
            DesignTokens.Colors.warning
        case .completed:
            DesignTokens.Colors.accent
        case .failed:
            DesignTokens.Colors.red
        }
    }

    private var statusBadge: some View {
        HStack(spacing: DesignTokens.Spacing.xsPlus) {
            Circle()
                .fill(statusTint)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)

            Text(statusSubtitle)
                .font(DesignTokens.Typography.footnote.weight(.semibold))
                .foregroundStyle(statusTint)
        }
        .padding(.horizontal, DesignTokens.Spacing.smPlus)
        .padding(.vertical, DesignTokens.Spacing.xsPlus)
        .background(statusTint.opacity(0.14), in: Capsule())
    }

    private var workoutTypeTitle: String {
        workoutController.workoutType?.displayName ?? L10n.localized("Workout", comment: "Fallback workout title")
    }

    private var pauseButtonTitle: String {
        switch workoutController.state {
        case .paused:
            L10n.localized("Resume Workout", comment: "Resume workout button title")
        default:
            L10n.localized("Pause Workout", comment: "Pause workout button title")
        }
    }

    private var pauseButtonIcon: String {
        switch workoutController.state {
        case .paused:
            "play.fill"
        default:
            "pause.fill"
        }
    }
}

private struct ElapsedReadout: View {
    let workoutController: WorkoutSessionController
    let fontSize: CGFloat

    private static let elapsedFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.zeroFormattingBehavior = [.pad]
        return formatter
    }()

    var body: some View {
        if workoutController.state == .active {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                content(Self.elapsedFormatter.string(from: workoutController.elapsedTime) ?? "00:00:00")
            }
        } else {
            content(Self.elapsedFormatter.string(from: workoutController.elapsedTime) ?? "00:00:00")
        }
    }

    private func content(_ text: String) -> some View {
        VStack(spacing: DesignTokens.Spacing.xs) {
            Text(text)
                .font(.system(size: fontSize, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(DesignTokens.Colors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.55)

            Text(L10n.localized("Elapsed", comment: "Workout metric title"))
                .font(DesignTokens.Typography.footnote.weight(.medium))
                .foregroundStyle(DesignTokens.Colors.textSecondary)
        }
        .accessibleStatistic(
            title: L10n.localized("Elapsed", comment: "Workout metric title"),
            value: text
        )
    }
}

#Preview("Active Workout") {
    @MainActor in
    let demoStore = DemoModeStore()
    let modelContext = PersistenceController(inMemory: true).container.mainContext
    let metricsSource = MotionLiveMetricsSource(motionService: MotionService())
    let controller = WorkoutSessionController(
        modelContext: modelContext,
        healthKitService: HealthKitServiceFallback(demoModeStore: demoStore),
        metricsSource: metricsSource,
        liveActivityManager: NoopLiveActivityManager()
    )

    NavigationStack {
        ActiveWorkoutView()
    }
    .environment(controller)
}

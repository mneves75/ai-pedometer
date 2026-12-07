import SwiftUI

/// One-tap daily goals on the goal page. They sit on the slider's grid, so choosing one and then
/// dragging lands on the same values.
enum OnboardingGoalPreset {
    static let sliderRange: ClosedRange<Double> = 1_000...20_000
    static let sliderStep: Double = 500
    static let values = [5_000, 7_500, 10_000, 12_500]
}

struct OnboardingView: View {
    @AppStorage(AppConstants.UserDefaultsKeys.onboardingCompleted) private var onboardingCompleted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(StepTrackingService.self) private var trackingService
    @Environment(HealthKitAuthorization.self) private var healthAuthorization
    @Environment(MotionAuthorization.self) private var motionAuthorization
    @State private var currentPage = 0
    @State private var dailyGoal: Double = Double(AppConstants.defaultDailyGoal)
    @State private var isRequestingPermissions = false
    @State private var showGoalSaveError = false
    @ScaledMetric(relativeTo: .largeTitle) private var goalValueFontSize = DesignTokens.FontSize.lg
    @ScaledMetric(relativeTo: .largeTitle) private var welcomeIconSize = 42
    @ScaledMetric(relativeTo: .title) private var heroIconSize = 38

    private static let pageCount = 3
    private var isLastPage: Bool { currentPage == Self.pageCount - 1 }

    var body: some View {
        ZStack {
            AmbientZenithBackground()

            TabView(selection: $currentPage) {
                welcomePage
                    .tag(0)

                goalPage
                    .tag(1)

                permissionsPage
                    .tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .accessibilityIdentifier("onboarding_pages")
            .overlay(alignment: .topTrailing) {
                // The Apple Health page is a pre-permission screen: its only action opens the system
                // alert (HIG, Privacy > Pre-alert screens), so it offers no way around it.
                if !isLastPage {
                    skipButton
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            footer
        }
        .alert(
            L10n.localized(
                "Unable to save goal. Please try again.",
                comment: "Goal editor save failure alert title"
            ),
            isPresented: $showGoalSaveError
        ) {
            Button(L10n.localized("OK", comment: "Dismiss alert button"), role: .cancel) {}
        }
    }

    // MARK: - Pages

    private var welcomePage: some View {
        onboardingScrollPage(spacing: DesignTokens.Spacing.xl) {
            VStack(spacing: DesignTokens.Spacing.lg) {
                ZStack {
                    Circle()
                        .fill(DesignTokens.Colors.accent.opacity(0.14))
                        .frame(width: 96, height: 96)
                        .overlay {
                            Circle()
                                .strokeBorder(DesignTokens.Colors.accent.opacity(0.22), lineWidth: 1)
                        }

                    Image(systemName: "figure.walk")
                        .font(.system(size: min(welcomeIconSize, 56), weight: .semibold))
                        .foregroundStyle(DesignTokens.Colors.accent)
                }
                .accessibilityHidden(true)

                VStack(spacing: DesignTokens.Spacing.xs) {
                    Text(L10n.localized("Welcome to AI Pedometer", comment: "Onboarding welcome title"))
                        .font(DesignTokens.Typography.largeTitle)
                        .bold()
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)

                    Text(L10n.localized(
                        "Steps, workouts and an AI coach that runs on your device.",
                        comment: "Onboarding welcome subtitle"
                    ))
                    .font(DesignTokens.Typography.body)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
                }
            }

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.none) {
                OnboardingFeatureRow(
                    symbol: "sparkles",
                    title: L10n.localized("AI on your device", comment: "Onboarding feature title"),
                    detail: L10n.localized(
                        "Insights, coaching and plans from Apple Intelligence on supported devices, without a cloud AI service.",
                        comment: "Onboarding feature detail for on-device AI"
                    )
                )
                Divider().padding(.leading, 44)
                OnboardingFeatureRow(
                    symbol: "lock.shield.fill",
                    title: L10n.localized("Private by design", comment: "Onboarding feature title"),
                    detail: L10n.localized(
                        "No account and no ads. The app never sends your health data to us or to third parties.",
                        comment: "Onboarding feature detail for privacy"
                    )
                )
                Divider().padding(.leading, 44)
                OnboardingFeatureRow(
                    symbol: "applewatch",
                    title: L10n.localized("iPhone, Apple Watch and widgets", comment: "Onboarding feature title"),
                    detail: L10n.localized(
                        "Your progress on your wrist and on your Home Screen.",
                        comment: "Onboarding feature detail for watch and widgets"
                    )
                )
                Divider().padding(.leading, 44)
                OnboardingFeatureRow(
                    symbol: "checkmark.seal.fill",
                    title: L10n.localized("Everything included", comment: "Onboarding feature title"),
                    detail: L10n.localized(
                        "Every feature comes with the app. No subscription.",
                        comment: "Onboarding feature detail for the one-time purchase"
                    )
                )
            }
            .padding(.horizontal, DesignTokens.Spacing.md)
            .padding(.vertical, DesignTokens.Spacing.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .calmCard(cornerRadius: DesignTokens.CornerRadius.xl)
        }
    }

    private var goalPage: some View {
        onboardingScrollPage(spacing: DesignTokens.Spacing.lg) {
            VStack(spacing: DesignTokens.Spacing.md) {
                ZStack {
                    Circle()
                        .fill(DesignTokens.Colors.accent.opacity(0.14))
                        .frame(width: 84, height: 84)
                        .overlay {
                            Circle()
                                .strokeBorder(DesignTokens.Colors.accent.opacity(0.22), lineWidth: 1)
                        }

                    Image(systemName: "target")
                        .font(.system(size: min(heroIconSize, 52), weight: .semibold))
                        .foregroundStyle(DesignTokens.Colors.accent)
                }
                .accessibilityHidden(true)

                VStack(spacing: DesignTokens.Spacing.sm) {
                    Text(L10n.localized("Set Your Daily Goal", comment: "Onboarding page title for goal setting"))
                        .font(DesignTokens.Typography.title)
                        .bold()
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)

                    Text(L10n.localized(
                        "Pick a goal you can reach on most days.",
                        comment: "Onboarding goal page subtitle"
                    ))
                    .font(DesignTokens.Typography.body)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(spacing: DesignTokens.Spacing.lg) {
                VStack(spacing: DesignTokens.Spacing.xxs) {
                    Text(Int(dailyGoal).formattedSteps)
                        .font(.system(size: min(goalValueFontSize, DesignTokens.FontSize.xxl), weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(DesignTokens.Colors.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .contentTransition(.numericText(value: dailyGoal))
                        .animation(reduceMotion ? nil : DesignTokens.Animation.snappy, value: dailyGoal)

                    Text(
                        Localization.format(
                            "%@ per day",
                            comment: "Label in goal editor showing unit per day",
                            ActivityTrackingMode.steps.unitName
                        )
                    )
                    .font(DesignTokens.Typography.subheadline.weight(.medium))
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
                }
                .accessibilityHidden(true)

                goalPresets

                Slider(
                    value: $dailyGoal,
                    in: OnboardingGoalPreset.sliderRange,
                    step: OnboardingGoalPreset.sliderStep
                )
                .tint(DesignTokens.Colors.accent)
                .accessibilityIdentifier(A11yID.Onboarding.goalSlider)
                .accessibilityLabel(L10n.localized("Daily step goal", comment: "Accessibility label for daily step goal slider"))
                .accessibilityValue(
                    Localization.format(
                        "%@ steps",
                        comment: "Step count with unit",
                        Int(dailyGoal).formattedSteps
                    )
                )
                .accessibilityHint(L10n.localized("You can change this later in settings.", comment: "Onboarding note about goal settings"))
            }
            .padding(DesignTokens.Spacing.lg)
            .calmCard(cornerRadius: DesignTokens.CornerRadius.xl)

            Text(L10n.localized("You can change this later in settings.", comment: "Onboarding note about goal settings"))
                .font(DesignTokens.Typography.subheadline)
                .foregroundStyle(DesignTokens.Colors.textPrimary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier(A11yID.Onboarding.goalNote)
        }
    }

    private var goalPresets: some View {
        VStack(spacing: DesignTokens.Spacing.sm) {
            HStack(spacing: DesignTokens.Spacing.sm) { goalPresetButtons(OnboardingGoalPreset.values.prefix(2)) }
            HStack(spacing: DesignTokens.Spacing.sm) { goalPresetButtons(OnboardingGoalPreset.values.suffix(2)) }
        }
        .glassContainer(spacing: DesignTokens.Spacing.sm)
    }

    private func goalPresetButtons(_ values: ArraySlice<Int>) -> some View {
        ForEach(values, id: \.self) { value in
            let isSelected = Int(dailyGoal) == value
            Button {
                HapticService.shared.tap()
                dailyGoal = Double(value)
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
            .accessibilityIdentifier(A11yID.Onboarding.goalPreset(value))
            .accessibilityLabel(Localization.format("%@ steps", comment: "Step count with unit", value.formattedSteps))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }

    private var permissionsPage: some View {
        onboardingScrollPage(spacing: DesignTokens.Spacing.xl) {
            VStack(spacing: DesignTokens.Spacing.lg) {
                ZStack {
                    Circle()
                        .fill(DesignTokens.Colors.accent.opacity(0.14))
                        .frame(width: 84, height: 84)
                        .overlay {
                            Circle()
                                .strokeBorder(DesignTokens.Colors.accent.opacity(0.22), lineWidth: 1)
                        }

                    Image(systemName: "heart.text.square.fill")
                        .font(.system(size: min(heroIconSize, 52), weight: .semibold))
                        .foregroundStyle(DesignTokens.Colors.accent)
                }
                .accessibilityHidden(true)

                VStack(spacing: DesignTokens.Spacing.xs) {
                    Text(L10n.localized("Connect Apple Health", comment: "Onboarding permissions page title"))
                        .font(DesignTokens.Typography.largeTitle)
                        .bold()
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)

                    Text(L10n.localized(
                        "AI Pedometer counts your steps with Apple Health and your device's motion sensor. iOS asks for each one next.",
                        comment: "Onboarding permissions explanation"
                    ))
                    .font(DesignTokens.Typography.body)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
                    .accessibilityIdentifier(A11yID.Onboarding.permissionsExplanation)
                }
            }

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.none) {
                OnboardingFeatureRow(
                    symbol: "heart.fill",
                    title: L10n.localized("Health", comment: "Permission label for Apple Health access"),
                    detail: L10n.localized(
                        "Reads steps, distance, floors, heart rate and workouts, and saves the workouts you record.",
                        comment: "Onboarding explanation of the Health permission"
                    )
                )
                Divider().padding(.leading, 44)
                OnboardingFeatureRow(
                    symbol: "figure.walk.motion",
                    title: L10n.localized("Motion & Fitness", comment: "Permission label for Motion & Fitness access"),
                    detail: L10n.localized(
                        "Counts steps live between Health updates.",
                        comment: "Onboarding explanation of the Motion & Fitness permission"
                    )
                )
                Divider().padding(.leading, 44)
                OnboardingFeatureRow(
                    symbol: "lock.fill",
                    title: L10n.localized("Stays with you", comment: "Onboarding privacy row title"),
                    detail: L10n.localized(
                        "The app never sends your health data to us or to third parties. You can change access anytime in Settings.",
                        comment: "Onboarding privacy row detail"
                    )
                )
            }
            .padding(.horizontal, DesignTokens.Spacing.md)
            .padding(.vertical, DesignTokens.Spacing.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .calmCard(cornerRadius: DesignTokens.CornerRadius.xl)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: DesignTokens.Spacing.md) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                ForEach(0..<Self.pageCount, id: \.self) { index in
                    Capsule()
                        .fill(index == currentPage ? DesignTokens.Colors.accent : DesignTokens.Colors.textQuaternary)
                        .frame(width: index == currentPage ? 22 : 8, height: 8)
                        .animation(reduceMotion ? nil : DesignTokens.Animation.snappy, value: currentPage)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(pageIndicatorAccessibilityLabel)
            .accessibilityAddTraits(.isStaticText)

            Button(action: handleNext) {
                Text(primaryButtonTitle)
                    .font(DesignTokens.Typography.headline)
                    .frame(maxWidth: .infinity)
            }
            .glassButton()
            .accessibilityIdentifier(primaryButtonIdentifier)
            .disabled(isLastPage && isRequestingPermissions)
            .accessibleButton(
                label: primaryButtonTitle,
                hint: isLastPage
                    ? L10n.localized(
                        "Asks iOS for Health and motion access, then opens the app",
                        comment: "Accessibility hint for the last onboarding button"
                    )
                    : L10n.localized("Moves to the next step", comment: "Accessibility hint for Next button in onboarding")
            )
        }
        .frame(maxWidth: DesignTokens.Sizing.onboardingContentMaxWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, DesignTokens.Spacing.mdPlus)
        .padding(.top, DesignTokens.Spacing.md)
        .padding(.bottom, DesignTokens.Spacing.md)
        .background(
            LinearGradient(
                colors: [
                    DesignTokens.Colors.surfaceGrouped.opacity(0),
                    DesignTokens.Colors.surfaceGrouped.opacity(0.92),
                    DesignTokens.Colors.surfaceGrouped
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        )
        .accessibilityElement(children: .contain)
    }

    private func onboardingScrollPage<Content: View>(
        spacing: CGFloat = DesignTokens.Spacing.lg,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let pageContent = content()
        return GeometryReader { proxy in
            ScrollView {
                VStack(spacing: spacing) {
                    pageContent
                }
                .frame(maxWidth: DesignTokens.Sizing.onboardingContentMaxWidth)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, DesignTokens.Spacing.mdPlus)
                .padding(.top, DesignTokens.Spacing.xxl)
                .padding(.bottom, DesignTokens.Sizing.onboardingPageBottomInset)
                // On iPad a short page would sit in the top half; center it there, keep iPhone top-aligned.
                .frame(minHeight: horizontalSizeClass == .regular ? proxy.size.height : nil)
            }
            .scrollIndicators(.hidden)
        }
    }

    /// The last page's single button opens the system permission alerts, so it reads "Continue",
    /// not "Allow" (HIG, Privacy > Pre-alert screens).
    private var primaryButtonTitle: String {
        if isLastPage && isRequestingPermissions {
            return L10n.localized("Requesting Access...", comment: "Onboarding permissions button while requesting access")
        }

        return isLastPage
            ? L10n.localized("Continue", comment: "Last onboarding button; opens the system permission alerts")
            : L10n.localized("Next", comment: "Onboarding navigation button")
    }

    private var primaryButtonIdentifier: String {
        isLastPage ? A11yID.Onboarding.getStartedButton : A11yID.Onboarding.nextButton
    }

    private var pageIndicatorAccessibilityLabel: String {
        Localization.format(
            "Step %lld of %lld",
            comment: "Accessibility label for onboarding page indicator",
            Int64(currentPage + 1),
            Int64(Self.pageCount)
        )
    }

    private var skipButton: some View {
        Button {
            HapticService.shared.tap()
            skipOnboarding()
        } label: {
            Text(L10n.localized("Skip", comment: "Onboarding skip button"))
                .font(DesignTokens.Typography.footnote.weight(.semibold))
                .foregroundStyle(DesignTokens.Colors.textSecondary)
                .padding(.horizontal, DesignTokens.Spacing.md)
                .frame(minWidth: DesignTokens.TouchTarget.minimum, minHeight: DesignTokens.TouchTarget.minimum)
                .contentShape(Capsule())
        }
        .glassCapsuleSurface(interactive: true)
        .padding(.horizontal, DesignTokens.Spacing.md)
        .padding(.top, DesignTokens.Spacing.sm)
        .accessibilityIdentifier(A11yID.Onboarding.skipButton)
        .accessibleButton(label: L10n.localized("Skip", comment: "Onboarding skip button"))
    }

    // MARK: - Actions

    private func handleNext() {
        HapticService.shared.tap()
        if !isLastPage {
            withAnimation(reduceMotion ? nil : DesignTokens.Animation.snappy) {
                currentPage += 1
            }
        } else {
            Task { await completeOnboarding() }
        }
    }

    private func skipOnboarding() {
        let didPersistGoal = trackingService.updateGoal(Int(dailyGoal))
        guard handleGoalPersistence(didPersistGoal) else { return }
        withAnimation(reduceMotion ? nil : DesignTokens.Animation.smooth) {
            onboardingCompleted = true
        }
        UserDefaults.standard.set(true, forKey: AppConstants.UserDefaultsKeys.onboardingCompleted)
        Loggers.app.info("onboarding.skipped")
    }

    private func completeOnboarding() async {
        let isUITesting = LaunchConfiguration.isUITesting()
        let didPersistGoal: Bool
        if isUITesting {
            didPersistGoal = trackingService.updateGoal(Int(dailyGoal))
        } else {
            await requestPermissionsIfNeeded()
            didPersistGoal = await trackingService.updateGoalAndRefresh(Int(dailyGoal))
        }

        guard handleGoalPersistence(didPersistGoal) else { return }
        if isUITesting {
            onboardingCompleted = true
            UserDefaults.standard.set(true, forKey: AppConstants.UserDefaultsKeys.onboardingCompleted)
            Loggers.app.info("onboarding.completed_set", metadata: ["value": "true"])
        } else {
            withAnimation(reduceMotion ? nil : DesignTokens.Animation.smooth) {
                onboardingCompleted = true
            }
        }
    }

    private func handleGoalPersistence(_ didPersistGoal: Bool) -> Bool {
        guard didPersistGoal else {
            HapticService.shared.error()
            showGoalSaveError = true
            return false
        }
        return true
    }

    private func requestPermissionsIfNeeded() async {
        guard !LaunchConfiguration.isTesting() else { return }
        guard !isRequestingPermissions else { return }
        isRequestingPermissions = true
        defer { isRequestingPermissions = false }

        await healthAuthorization.refreshStatus()
        motionAuthorization.refreshStatus()

        if healthAuthorization.status == .shouldRequest {
            do {
                try await healthAuthorization.requestAuthorization()
            } catch {
                // A denial is not an error for onboarding: the Dashboard offers Health access again.
                Loggers.health.warning("onboarding.healthkit_request_failed", metadata: [
                    "error": error.localizedDescription
                ])
            }
        }

        if motionAuthorization.status == .notDetermined {
            await trackingService.requestMotionAccessProbe()
        }

        await healthAuthorization.refreshStatus()
        motionAuthorization.refreshStatus()
    }
}

/// An icon, a title and one sentence, read by VoiceOver as a single element.
private struct OnboardingFeatureRow: View {
    let symbol: String
    let title: String
    let detail: String
    @ScaledMetric(relativeTo: .body) private var iconBoxSize: CGFloat = 32

    var body: some View {
        HStack(alignment: .top, spacing: DesignTokens.Spacing.sm) {
            Image(systemName: symbol)
                .font(DesignTokens.Typography.callout.weight(.semibold))
                .foregroundStyle(DesignTokens.Colors.accent)
                .frame(width: min(iconBoxSize, 44), height: min(iconBoxSize, 44))
                .background(
                    DesignTokens.Colors.accent.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.xs, style: .continuous)
                )
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                Text(title)
                    .font(DesignTokens.Typography.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(DesignTokens.Typography.footnote)
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, DesignTokens.Spacing.sm)
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    let persistence = PersistenceController.shared
    let goalService = GoalService(persistence: persistence)
    let streakCalculator = StreakCalculator(stepAggregator: StepDataAggregator(), goalService: goalService)
    let badgeService = BadgeService(persistence: persistence)
    let healthAuthorization = HealthKitAuthorization()
    let motionAuthorization = MotionAuthorization()
    return OnboardingView()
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
        .environment(motionAuthorization)
}

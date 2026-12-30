import SwiftUI

struct OnboardingView: View {
    @AppStorage(AppConstants.UserDefaultsKeys.onboardingCompleted) private var onboardingCompleted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(StepTrackingService.self) private var trackingService
    @Environment(HealthKitAuthorization.self) private var healthAuthorization
    @Environment(MotionAuthorization.self) private var motionAuthorization
    @State private var currentPage = 0
    @State private var dailyGoal: Double = Double(AppConstants.defaultDailyGoal)
    @State private var isCompleting = false
    @State private var isRequestingPermissions = false
    @State private var showGoalSaveError = false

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
            .disabled(isCompleting)
            .accessibilityIdentifier("onboarding_pages")
            .overlay(alignment: .topTrailing) {
                // The Apple Health page is a pre-permission screen: its only action opens the system
                // alert (HIG, Privacy > Pre-alert screens), so it offers no way around it.
                if !isLastPage && !isCompleting {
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
        OnboardingPage(
            symbol: "figure.walk",
            title: L10n.localized("Welcome to AI Pedometer", comment: "Onboarding welcome title"),
            subtitle: L10n.localized(
                "Steps, workouts and an AI coach that runs on your device.",
                comment: "Onboarding welcome subtitle"
            )
        ) {
            OnboardingFeatureList(features: [
                OnboardingFeature(
                    symbol: "sparkles",
                    title: L10n.localized("AI on your device", comment: "Onboarding feature title"),
                    detail: L10n.localized(
                        "An AI coach that uses Apple Intelligence on supported devices, without a cloud AI service.",
                        comment: "Onboarding feature detail for on-device AI"
                    )
                ),
                OnboardingFeature(
                    symbol: "lock.shield.fill",
                    title: L10n.localized("Private by design", comment: "Onboarding feature title"),
                    detail: L10n.localized(
                        "No account and no ads. The app never sends your health data to us or to third parties.",
                        comment: "Onboarding feature detail for privacy"
                    )
                ),
                OnboardingFeature(
                    symbol: "applewatch",
                    title: L10n.localized("iPhone, Apple Watch and widgets", comment: "Onboarding feature title"),
                    detail: L10n.localized(
                        "Your progress on your wrist and on your Home Screen.",
                        comment: "Onboarding feature detail for watch and widgets"
                    )
                ),
                OnboardingFeature(
                    symbol: "checkmark.seal.fill",
                    title: L10n.localized("Everything included", comment: "Onboarding feature title"),
                    detail: L10n.localized(
                        "Every feature comes with the app. No subscription.",
                        comment: "Onboarding feature detail for the one-time purchase"
                    )
                ),
            ])
        }
    }

    private var goalPage: some View {
        OnboardingPage(
            symbol: "target",
            title: L10n.localized("Set Your Daily Goal", comment: "Onboarding page title for goal setting"),
            subtitle: L10n.localized("Pick a goal you can reach on most days.", comment: "Onboarding goal page subtitle")
        ) {
            GoalPicker(goal: $dailyGoal, unitName: ActivityTrackingMode.steps.unitName)

            Text(L10n.localized("You can change this later in settings.", comment: "Onboarding note about goal settings"))
                .font(DesignTokens.Typography.subheadline)
                .foregroundStyle(DesignTokens.Colors.textPrimary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier(A11yID.Onboarding.goalNote)
        }
    }

    private var permissionsPage: some View {
        OnboardingPage(
            symbol: "heart.text.square.fill",
            title: L10n.localized("Connect Apple Health", comment: "Onboarding permissions page title"),
            subtitle: L10n.localized(
                "AI Pedometer counts your steps with Apple Health and your device's motion sensor. iOS asks for each one next.",
                comment: "Onboarding permissions explanation"
            ),
            subtitleID: A11yID.Onboarding.permissionsExplanation
        ) {
            OnboardingFeatureList(features: [
                OnboardingFeature(
                    symbol: "heart.fill",
                    title: L10n.localized("Health", comment: "Permission label for Apple Health access"),
                    detail: L10n.localized(
                        "Reads steps, distance, floors, heart rate and workouts, and saves the workouts you record.",
                        comment: "Onboarding explanation of the Health permission"
                    )
                ),
                OnboardingFeature(
                    symbol: "figure.walk.motion",
                    title: L10n.localized("Motion & Fitness", comment: "Permission label for Motion & Fitness access"),
                    detail: L10n.localized(
                        "Counts steps live between Health updates.",
                        comment: "Onboarding explanation of the Motion & Fitness permission"
                    )
                ),
                OnboardingFeature(
                    symbol: "lock.fill",
                    title: L10n.localized("Stays with you", comment: "Onboarding privacy row title"),
                    detail: L10n.localized(
                        "The app never sends your health data to us or to third parties. You can change access anytime in Settings.",
                        comment: "Onboarding privacy row detail"
                    )
                ),
            ])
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
                    .actionProgress(isCompleting, status: completionStatus)
                    .tint(DesignTokens.Colors.onAccent)
            }
            .glassButton()
            .accessibilityIdentifier(primaryButtonIdentifier)
            .disabled(isCompleting)
            .accessibleButton(
                label: isCompleting ? completionStatus : primaryButtonTitle,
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

    /// The last page's single button opens the system permission alerts, so it reads "Continue",
    /// not "Allow" (HIG, Privacy > Pre-alert screens).
    private var primaryButtonTitle: String {
        return isLastPage
            ? L10n.localized("Continue", comment: "Last onboarding button; opens the system permission alerts")
            : L10n.localized("Next", comment: "Onboarding navigation button")
    }

    private var completionStatus: String {
        isRequestingPermissions
            ? L10n.localized("Requesting Access...", comment: "Onboarding permissions button while requesting access")
            : L10n.localized("Loading...", comment: "Onboarding progress")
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
                // Floats over the page, so it stops growing before it covers the hero artwork.
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .foregroundStyle(DesignTokens.Colors.textSecondary)
                .padding(.horizontal, DesignTokens.Spacing.md)
                .frame(minWidth: DesignTokens.TouchTarget.minimum, minHeight: DesignTokens.TouchTarget.minimum)
                .contentShape(Capsule())
        }
        .glassCapsuleSurface()
        .padding(.horizontal, DesignTokens.Spacing.md)
        .padding(.top, DesignTokens.Spacing.sm)
        .accessibilityIdentifier(A11yID.Onboarding.skipButton)
        .accessibleButton(label: L10n.localized("Skip", comment: "Onboarding skip button"))
    }

    // MARK: - Actions

    private func handleNext() {
        guard !isCompleting else { return }
        HapticService.shared.tap()
        if !isLastPage {
            withAnimation(reduceMotion ? nil : DesignTokens.Animation.snappy) {
                currentPage += 1
            }
        } else {
            isCompleting = true
            Task {
                defer { isCompleting = false }
                await completeOnboarding()
            }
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
        let isUITesting = LaunchConfiguration.isUITesting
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
        guard !LaunchConfiguration.isTesting else { return }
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

/// A page that scrolls when it has to: its symbol, title and subtitle, then its own content.
private struct OnboardingPage<Content: View>: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ScaledMetric(relativeTo: .title) private var symbolSize = 40
    let symbol: String
    let title: String
    let subtitle: String
    var subtitleID = ""
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: DesignTokens.Spacing.xl) {
                    header
                    content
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

    private var header: some View {
        VStack(spacing: DesignTokens.Spacing.xs) {
            Image(systemName: symbol)
                .font(.system(size: min(symbolSize, 54), weight: .semibold))
                .foregroundStyle(DesignTokens.Colors.accent)
                .frame(width: 88, height: 88)
                .background(DesignTokens.Colors.accent.opacity(0.14), in: Circle())
                .overlay {
                    Circle().strokeBorder(DesignTokens.Colors.accent.opacity(0.22), lineWidth: 1)
                }
                .accessibilityHidden(true)
                .padding(.bottom, DesignTokens.Spacing.mdPlus)

            Text(title)
                .font(DesignTokens.Typography.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)

            Text(subtitle)
                .font(DesignTokens.Typography.body)
                .foregroundStyle(DesignTokens.Colors.textSecondary)
                .accessibilityIdentifier(subtitleID)
        }
        .multilineTextAlignment(.center)
    }
}

private struct OnboardingFeature {
    let symbol: String
    let title: String
    let detail: String
}

/// An icon, a title and one sentence per row, each read by VoiceOver as a single element.
private struct OnboardingFeatureList: View {
    let features: [OnboardingFeature]

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.none) {
            ForEach(features, id: \.symbol) { feature in
                if feature.symbol != features.first?.symbol {
                    Divider().padding(.leading, 44)
                }
                HStack(alignment: .top, spacing: DesignTokens.Spacing.sm) {
                    IconBadge(systemName: feature.symbol, cornerRadius: DesignTokens.CornerRadius.xs)

                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                        Text(feature.title)
                            .font(DesignTokens.Typography.subheadline.weight(.semibold))
                            .foregroundStyle(DesignTokens.Colors.textPrimary)
                        Text(feature.detail)
                            .font(DesignTokens.Typography.footnote)
                            .foregroundStyle(DesignTokens.Colors.textSecondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, DesignTokens.Spacing.sm)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.md)
        .padding(.vertical, DesignTokens.Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .calmCard()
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

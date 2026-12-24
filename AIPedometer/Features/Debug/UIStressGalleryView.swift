#if DEBUG
import SwiftUI

/// Debug-only stress screen: the shared cards and rows fed kind, worst-case, zero and single-item data
/// at their real container width. Open it from Settings > Debug, or launch with
/// `-ui-stress-gallery <demo|worst|empty|one>`. Combine with the largest text size and pt-BR.
struct UIStressGalleryView: View {
    enum Dataset: String, CaseIterable {
        case demo, worst, empty, one

        var title: String {
            switch self {
            case .demo: "Demo data"
            case .worst: "Worst case"
            case .empty: "Empty"
            case .one: "One"
            }
        }
    }

    static let launchArgument = "-ui-stress-gallery"

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var dataset = Dataset(
        rawValue: UserDefaults.standard.string(forKey: String(launchArgument.dropFirst())) ?? ""
    ) ?? .demo

    private var fixture: Fixture { Fixture(dataset) }

    var body: some View {
        let fixture = fixture
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
                DailyProgressRing(
                    steps: fixture.steps,
                    goal: fixture.goal,
                    progress: min(Double(fixture.steps) / Double(max(fixture.goal, 1)), 1),
                    unitName: fixture.mode.unitName,
                    isRevealed: true
                )
                .frame(maxWidth: .infinity)

                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(), spacing: DesignTokens.Spacing.smPlus),
                        count: dynamicTypeSize.isAccessibilitySize ? 1 : 2
                    ),
                    spacing: DesignTokens.Spacing.smPlus
                ) {
                    StatCard(icon: "figure.walk", title: L10n.localized("Distance"), value: fixture.distance.formattedDistance(), color: DesignTokens.Colors.accent, accessibilityIdentifier: "stress_distance")
                    StatCard(icon: "flame.fill", title: L10n.localized("Calories", comment: "Dashboard stat card title"), value: "\(fixture.calories.formattedCalories()) \(L10n.localized("kcal", comment: "Calories unit"))", color: DesignTokens.Colors.orange, accessibilityIdentifier: "stress_calories")
                    StatCard(icon: "heart.fill", title: L10n.localized("Heart Rate", comment: "Dashboard stat card title"), value: fixture.heartRate, color: DesignTokens.Colors.red, accessibilityIdentifier: "stress_heart")
                }

                VStack(spacing: DesignTokens.Spacing.none) {
                    ForEach(fixture.summaries) { HistoryRow(summary: $0, activityMode: fixture.mode) }
                }
                .calmCard()

                BadgeGrid(badges: fixture.badges) { _ in }

                ScrollView(.horizontal) {
                    HStack(spacing: DesignTokens.Spacing.smPlus) {
                        ForEach(fixture.workouts, id: \.startTime) { WorkoutCard(workout: $0) }
                    }
                }

                AdviceCard(title: fixture.words, fact: fixture.words, detail: fixture.words, ownAdvice: fixture.words, ask: nil)
                AdviceCard(title: fixture.words, fact: fixture.words, ownAdvice: fixture.words, ask: { _ in fixture.words })
                AdviceCard(title: fixture.words, fact: fixture.words, ownAdvice: fixture.words, isLoading: true, ask: { _ in "" })
                AIErrorRow(message: fixture.words) {}
                WorkoutPlanCard(suggestion: fixture.suggestion, mode: fixture.mode) {}

                ForEach(fixture.messages) { ChatMessageView(message: $0) }
            }
            .padding(.horizontal, DesignTokens.Spacing.mdPlus)
            .padding(.bottom, DesignTokens.Spacing.xxl)
        }
        .background(AmbientZenithBackground())
        .safeAreaInset(edge: .bottom) {
            Picker(selection: $dataset) {
                ForEach(Dataset.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
            } label: {
                Text(verbatim: "Dataset")
            }
            .pickerStyle(.segmented)
            .padding(DesignTokens.Spacing.md)
            .background(.bar)
        }
        .navigationTitle(Text(verbatim: "UI Stress"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One dataset for every component, shaped like the values the services hand to the views.
@MainActor
private struct Fixture {
    var mode = ActivityTrackingMode.steps
    var steps = 8_420
    var goal = 10_000
    var distance = 6_180.0
    var calories = 312.0
    var heartRate = "72 \(L10n.localized("bpm", comment: "Heart rate unit"))"
    var summaries: [DailyStepSummary] = []
    var badges: [BadgeDisplayItem] = []
    var workouts: [WorkoutSession] = []
    var words = "You're past halfway to today's goal."
    var suggestion = WorkoutSuggestion(today: 8_420, goal: 10_000, recent: nil, isWeekend: false)
    var messages: [ChatMessage] = []

    init(_ dataset: UIStressGalleryView.Dataset) {
        let day: (Int) -> Date = { Calendar.current.date(byAdding: .day, value: -$0, to: .now) ?? .now }
        let titles = BadgeType.allCases.sorted { $0.localizedTitle.count > $1.localizedTitle.count }
        switch dataset {
        case .demo:
            summaries = (0..<3).map { DailyStepSummary(date: day($0), steps: 9_800 - $0 * 1_700, distance: 6_000, floors: 8, calories: 300, goal: 8_000) }
            badges = titles.suffix(2).enumerated().map { BadgeDisplayItem(type: $1, isEarned: $0 == 0, earnedBadge: nil) }
            workouts = [WorkoutSession(type: .outdoorWalk, startTime: day(0), endTime: day(0).addingTimeInterval(1_860), steps: 3_210, distance: 2_400)]
            messages = [ChatMessage(role: .user, content: "How am I doing?"), ChatMessage(role: .assistant, content: "You're at 84% of today's goal.")]
        case .worst:
            let longWord = "Pneumoultramicroscopicossilicovulcanoconiótico"
            let paragraphs = "Você caminhou 1.234.567 impulsos nesta semana, o maior volume desde que começou a registrar.\n\nMantenha a regularidade: \(longWord) não é desculpa para pular o treino de quinta-feira.\n\nhttps://example.com/workspaces/acme/projects/q3-launch/docs/9f8e7d6c5b4a?tab=comments&filter=unresolved"
            mode = .wheelchairPushes
            steps = 1_234_567
            goal = 1_000_000
            distance = 1_234_567
            calories = 123_456
            heartRate = "218 \(L10n.localized("bpm", comment: "Heart rate unit")) · há 23 h"
            summaries = [
                DailyStepSummary(date: day(0), steps: 1_234_567, distance: 9, floors: 1, calories: 1, goal: 1_000_000),
                DailyStepSummary(date: day(1), steps: 1, distance: 0, floors: 0, calories: 0, goal: 1_000_000),
                DailyStepSummary(date: day(340), steps: 0, distance: 0, floors: 0, calories: 0, goal: 1)
            ]
            badges = titles.prefix(3).enumerated().map { BadgeDisplayItem(type: $1, isEarned: $0 != 1, earnedBadge: nil) }
            workouts = [
                WorkoutSession(type: .outdoorRun, startTime: day(400), endTime: day(400).addingTimeInterval(86_399), steps: 1_234_567, distance: 1_234_567),
                WorkoutSession(type: .hike, startTime: day(0), endTime: nil, steps: 0, distance: 0)
            ]
            words = paragraphs
            let plan = TrainingPlanRecord()
            plan.name = "Plano de recuperação pós-maratona para quem voltou a caminhar depois da cirurgia no joelho"
            plan.weeklyTargets = [WeeklyTarget(weekNumber: 1, dailyStepTarget: 1_234_567, activeDaysRequired: 7, focusTip: paragraphs)]
            suggestion = WorkoutSuggestion(plan) ?? suggestion
            messages = [
                ChatMessage(role: .user, content: paragraphs),
                ChatMessage(role: .assistant, content: paragraphs, terminalError: .tokenLimitExceeded),
                ChatMessage(role: .user, content: "J"),
                ChatMessage(role: .assistant, content: longWord + longWord)
            ]
        case .empty:
            steps = 0
            goal = 0
            distance = 0
            calories = 0
            heartRate = L10n.localized("No Data", comment: "Dashboard stat fallback when a metric has no value")
            words = ""
        case .one:
            steps = 1
            goal = 1
            distance = 1
            calories = 1
            summaries = [DailyStepSummary(date: day(0), steps: 1, distance: 1, floors: 1, calories: 1, goal: 1)]
            badges = [BadgeDisplayItem(type: titles[0], isEarned: true, earnedBadge: nil)]
            workouts = [WorkoutSession(type: .indoorWalk, startTime: day(1), endTime: day(1).addingTimeInterval(1), steps: 1, distance: 1)]
            words = "J"
            messages = [ChatMessage(role: .assistant, content: "Ok")]
        }
    }
}
#endif

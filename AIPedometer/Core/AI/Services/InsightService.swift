import Foundation
import FoundationModels

@MainActor
@Observable
final class InsightService {
    private let foundationModelsService: any FoundationModelsServiceProtocol
    private let healthKitService: any HealthKitServiceProtocol
    private let goalService: GoalService
    private let dataStore: SharedDataStore
    private let userDefaults: UserDefaults
    private let now: @MainActor () -> Date
    
    private var cachedDailyInsight: (
        date: Date,
        steps: Int,
        goal: Int,
        activityMode: ActivityTrackingMode,
        insight: DailyInsight
    )?
    private var cachedWeeklyAnalysis: (
        weekStart: Date,
        activityMode: ActivityTrackingMode,
        analysis: WeeklyTrendAnalysis
    )?
    /// Keyed by activity mode as well: the same count means different things for steps and wheelchair pushes,
    /// and the text names the unit, so a cached steps recommendation is wrong after a mode switch.
    private var cachedWorkoutRecommendation: (
        date: Date,
        steps: Int,
        goal: Int,
        activityMode: ActivityTrackingMode,
        recommendation: AIWorkoutRecommendation
    )?
    private var weeklyAnalysisFlight: (
        id: UUID,
        weekStart: Date,
        activityMode: ActivityTrackingMode,
        cacheGeneration: UInt64,
        task: Task<WeeklyTrendAnalysis, Never>
    )?
    private var weeklyAnalysisCacheGeneration: UInt64 = 0
    private var lastSeenDay: Date?

    private(set) var isGeneratingDailyInsight = false
    private(set) var isGeneratingWeeklyAnalysis = false
    @ObservationIgnored private var isGeneratingWorkoutRecommendation = false
    @ObservationIgnored private var dailyInsightWaiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
    @ObservationIgnored private var workoutRecommendationWaiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
    private enum GenerationWaiterQueue {
        case dailyInsight
        case workoutRecommendation
    }
    private(set) var lastError: AIServiceError?
    private(set) var dailyInsightError: AIServiceError?
    private(set) var weeklyAnalysisError: AIServiceError?
    private(set) var workoutRecommendationError: AIServiceError?
    
    init(
        foundationModelsService: any FoundationModelsServiceProtocol,
        healthKitService: any HealthKitServiceProtocol,
        goalService: GoalService,
        dataStore: SharedDataStore,
        userDefaults: UserDefaults = .standard,
        now: @escaping @MainActor () -> Date = { .now }
    ) {
        self.foundationModelsService = foundationModelsService
        self.healthKitService = healthKitService
        self.goalService = goalService
        self.dataStore = dataStore
        self.userDefaults = userDefaults
        self.now = now
    }
    
    func generateDailyInsight(forceRefresh: Bool = false) async throws(AIServiceError) -> DailyInsight {
        try await waitForGenerationSlot(.dailyInsight)
        isGeneratingDailyInsight = true
        defer {
            isGeneratingDailyInsight = false
            resumeWaiters(in: .dailyInsight)
        }
        checkDayRolloverAndClearCache()
        let today = Calendar.current.startOfDay(for: now())
        let activityMode = ActivitySettings.current(userDefaults: userDefaults).activityMode
        let todayData = await fetchTodayActivityData()
        
        if !forceRefresh, let cached = cachedDailyInsight {
            if Calendar.current.isDate(cached.date, inSameDayAs: today),
               cached.steps == todayData.steps,
               cached.goal == todayData.goal,
               cached.activityMode == activityMode {
                return cached.insight
            }
        }

        lastError = nil
        dailyInsightError = nil
        
        let prompt = buildDailyInsightPrompt(data: todayData)

        let signpostState = Signposts.ai.begin("DailyInsight")
        defer { Signposts.ai.end("DailyInsight", signpostState) }

        do {
            let insight: DailyInsight = try await foundationModelsService.respond(
                to: prompt,
                as: DailyInsight.self
            )
            try throwIfCancelled(.generationFailed(underlying: "Cancelled"))
            cachedDailyInsight = (today, todayData.steps, todayData.goal, activityMode, insight)
            Loggers.ai.info("ai.daily_insight_generated")
            return insight
        } catch {
            // A caller that went away (a view's `.task` on disappear) is not a failure to show on return.
            if !Task.isCancelled {
                lastError = error
                dailyInsightError = error
            }
            Loggers.ai.error("ai.daily_insight_failed", metadata: ["error": error.logDescription])
            throw error
        }
    }
    
    func generateWeeklyAnalysis(forceRefresh: Bool = false) async throws(AIServiceError) -> WeeklyTrendAnalysis {
        while true {
            checkDayRolloverAndClearCache()
            let calendar = Calendar.current
            let currentDate = now()
            let weekStart = calendar.dateInterval(of: .weekOfYear, for: currentDate)?.start ?? currentDate
            let activityMode = ActivitySettings.current(userDefaults: userDefaults).activityMode
            let cacheGeneration = weeklyAnalysisCacheGeneration

            if !forceRefresh,
               let cached = cachedWeeklyAnalysis,
               cached.activityMode == activityMode,
               calendar.isDate(cached.weekStart, equalTo: weekStart, toGranularity: .weekOfYear) {
                return cached.analysis
            }

            if let flight = weeklyAnalysisFlight {
                let analysis = await flight.task.value
                finishWeeklyAnalysisFlight(id: flight.id)

                guard isWeeklyAnalysisResultCurrent(
                    weekStart: flight.weekStart,
                    activityMode: flight.activityMode,
                    cacheGeneration: flight.cacheGeneration
                ) else { continue }
                return analysis
            }

            let flightID = UUID()
            isGeneratingWeeklyAnalysis = true
            lastError = nil
            weeklyAnalysisError = nil
            let task = Task { @MainActor in
                await self.performWeeklyAnalysis(
                    weekStart: weekStart,
                    activityMode: activityMode,
                    cacheGeneration: cacheGeneration
                )
            }
            weeklyAnalysisFlight = (flightID, weekStart, activityMode, cacheGeneration, task)

            let analysis = await task.value
            finishWeeklyAnalysisFlight(id: flightID)
            guard isWeeklyAnalysisResultCurrent(
                weekStart: weekStart,
                activityMode: activityMode,
                cacheGeneration: cacheGeneration
            ) else { continue }
            return analysis
        }
    }

    private func performWeeklyAnalysis(
        weekStart: Date,
        activityMode: ActivityTrackingMode,
        cacheGeneration: UInt64
    ) async -> WeeklyTrendAnalysis {
        let signpostState = Signposts.ai.begin("WeeklyAnalysis")
        defer { Signposts.ai.end("WeeklyAnalysis", signpostState) }

        let weekData: WeekActivityData
        do {
            weekData = try await fetchWeekActivityData()
        } catch let error as AIServiceError {
            let fallback = fallbackWeeklyAnalysis(reason: .fetchError)
            publishWeeklyAnalysis(
                fallback,
                error: error,
                weekStart: weekStart,
                activityMode: activityMode,
                cacheGeneration: cacheGeneration
            )
            Loggers.ai.warning("ai.weekly_analysis_fallback", metadata: [
                "reason": WeeklyFallbackReason.fetchError.rawValue,
                "error": error.logDescription
            ])
            return fallback
        } catch {
            let mappedError = AIServiceError.generationFailed(underlying: error.localizedDescription)
            let fallback = fallbackWeeklyAnalysis(reason: .fetchError)
            publishWeeklyAnalysis(
                fallback,
                error: mappedError,
                weekStart: weekStart,
                activityMode: activityMode,
                cacheGeneration: cacheGeneration
            )
            Loggers.ai.warning("ai.weekly_analysis_fallback", metadata: [
                "reason": WeeklyFallbackReason.fetchError.rawValue,
                "error": mappedError.logDescription
            ])
            return fallback
        }

        if weekData.summaries.isEmpty {
            let fallback = fallbackWeeklyAnalysis(reason: .noData)
            publishWeeklyAnalysis(
                fallback,
                weekStart: weekStart,
                activityMode: activityMode,
                cacheGeneration: cacheGeneration
            )
            Loggers.ai.info("ai.weekly_analysis_fallback", metadata: [
                "reason": WeeklyFallbackReason.noData.rawValue
            ])
            return fallback
        }

        let prompt = buildWeeklyAnalysisPrompt(data: weekData)
        do {
            let analysis: WeeklyTrendAnalysis = try await foundationModelsService.respond(
                to: prompt,
                as: WeeklyTrendAnalysis.self
            )

            publishWeeklyAnalysis(
                analysis,
                weekStart: weekStart,
                activityMode: activityMode,
                cacheGeneration: cacheGeneration
            )
            Loggers.ai.info("ai.weekly_analysis_generated")
            return analysis
        } catch let error {
            let reason: WeeklyFallbackReason = if case .guardrailViolation = error {
                .guardrail
            } else {
                .generationFailure
            }
            let fallback = fallbackWeeklyAnalysis(from: weekData, reason: reason)
            publishWeeklyAnalysis(
                fallback,
                error: error,
                weekStart: weekStart,
                activityMode: activityMode,
                cacheGeneration: cacheGeneration
            )
            Loggers.ai.warning("ai.weekly_analysis_fallback", metadata: [
                "reason": reason.rawValue,
                "error": error.logDescription
            ])
            return fallback
        }
    }
    
    func generateWorkoutRecommendation(forceRefresh: Bool = false) async throws(AIServiceError) -> AIWorkoutRecommendation {
        try await waitForGenerationSlot(.workoutRecommendation)
        isGeneratingWorkoutRecommendation = true
        defer {
            isGeneratingWorkoutRecommendation = false
            resumeWaiters(in: .workoutRecommendation)
        }
        lastError = nil
        workoutRecommendationError = nil

        checkDayRolloverAndClearCache()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now())
        let activityMode = ActivitySettings.current(userDefaults: userDefaults).activityMode
        let todayData = await fetchTodayActivityData()
        let currentGoal = goalService.currentGoal

        if !forceRefresh, let cached = cachedWorkoutRecommendation {
            if calendar.isDate(cached.date, inSameDayAs: today),
               cached.steps == todayData.steps,
               cached.goal == currentGoal,
               cached.activityMode == activityMode {
                return cached.recommendation
            }
        }

        let signpostState = Signposts.ai.begin("WorkoutRecommendation")
        defer { Signposts.ai.end("WorkoutRecommendation", signpostState) }

        let weekData: WeekActivityData
        do {
            weekData = try await fetchWeekActivityData()
        } catch let error as AIServiceError {
            try throwIfCancelled(error)
            lastError = error
            workoutRecommendationError = error
            let fallback = fallbackWorkoutRecommendation(
                weekData: nil,
                todayData: todayData,
                currentGoal: currentGoal
            )
            Loggers.ai.warning("ai.workout_recommendation_fallback", metadata: [
                "reason": "fetch_failed",
                "error": error.logDescription
            ])
            return fallback
        } catch {
            let mappedError = AIServiceError.generationFailed(underlying: error.localizedDescription)
            try throwIfCancelled(mappedError)
            lastError = mappedError
            workoutRecommendationError = mappedError
            let fallback = fallbackWorkoutRecommendation(
                weekData: nil,
                todayData: todayData,
                currentGoal: currentGoal
            )
            Loggers.ai.warning("ai.workout_recommendation_fallback", metadata: [
                "reason": "fetch_failed",
                "error": mappedError.logDescription
            ])
            return fallback
        }

        do {
            let prompt = buildWorkoutRecommendationPrompt(
                weekData: weekData,
                todayData: todayData,
                currentGoal: currentGoal
            )

            let recommendation: AIWorkoutRecommendation = try await foundationModelsService.respond(
                to: prompt,
                as: AIWorkoutRecommendation.self
            )
            try throwIfCancelled(.generationFailed(underlying: "Cancelled"))
            try validateWorkoutRecommendation(recommendation)
            cachedWorkoutRecommendation = (today, todayData.steps, currentGoal, activityMode, recommendation)
            Loggers.ai.info("ai.workout_recommendation_generated", metadata: [
                "intent": recommendation.intent.rawValue,
                "targetSteps": "\(recommendation.targetSteps)"
            ])
            return recommendation
        } catch let error {
            try throwIfCancelled(error)
            lastError = error
            workoutRecommendationError = error
            let fallback = fallbackWorkoutRecommendation(
                weekData: weekData,
                todayData: todayData,
                currentGoal: currentGoal
            )
            Loggers.ai.warning("ai.workout_recommendation_fallback", metadata: [
                "reason": error.logDescription
            ])
            return fallback
        }
    }
    
    private func isQueueBusy(_ queue: GenerationWaiterQueue) -> Bool {
        switch queue {
        case .dailyInsight: isGeneratingDailyInsight
        case .workoutRecommendation: isGeneratingWorkoutRecommendation
        }
    }

    private func storeWaiter(_ continuation: CheckedContinuation<Void, any Error>, id: UUID, in queue: GenerationWaiterQueue) {
        switch queue {
        case .dailyInsight: dailyInsightWaiters[id] = continuation
        case .workoutRecommendation: workoutRecommendationWaiters[id] = continuation
        }
    }

    private func takeWaiter(id: UUID, in queue: GenerationWaiterQueue) -> CheckedContinuation<Void, any Error>? {
        switch queue {
        case .dailyInsight: dailyInsightWaiters.removeValue(forKey: id)
        case .workoutRecommendation: workoutRecommendationWaiters.removeValue(forKey: id)
        }
    }

    private func waitForGenerationSlot(_ queue: GenerationWaiterQueue) async throws(AIServiceError) {
        while isQueueBusy(queue) {
            try throwIfCancelled(.generationFailed(underlying: "Cancelled"))
            let waiterID = UUID()
            do {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                        if Task.isCancelled {
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                        storeWaiter(continuation, id: waiterID, in: queue)
                    }
                } onCancel: {
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if let continuation = self.takeWaiter(id: waiterID, in: queue) {
                            continuation.resume(throwing: CancellationError())
                        }
                    }
                }
            } catch is CancellationError {
                throw .generationFailed(underlying: "Cancelled")
            } catch {
                throw .generationFailed(underlying: error.localizedDescription)
            }
        }
        try throwIfCancelled(.generationFailed(underlying: "Cancelled"))
    }

    private func resumeWaiters(in queue: GenerationWaiterQueue) {
        let pending: [UUID: CheckedContinuation<Void, any Error>]
        switch queue {
        case .dailyInsight:
            pending = dailyInsightWaiters
            dailyInsightWaiters.removeAll()
        case .workoutRecommendation:
            pending = workoutRecommendationWaiters
            workoutRecommendationWaiters.removeAll()
        }
        for (_, continuation) in pending {
            continuation.resume()
        }
    }

    /// A cancelled caller gets its error back instead of a fallback. The fallback would otherwise be cached
    /// for the rest of the day, so returning to the screen showed generic advice instead of generating.
    private func throwIfCancelled(_ error: AIServiceError) throws(AIServiceError) {
        guard Task.isCancelled else { return }
        Loggers.ai.info("ai.generation_cancelled")
        throw error
    }

    private func validateWorkoutRecommendation(_ recommendation: AIWorkoutRecommendation) throws(AIServiceError) {
        guard (1...5).contains(recommendation.difficulty),
              (1_000...30_000).contains(recommendation.targetSteps),
              (10...180).contains(recommendation.estimatedMinutes),
              !recommendation.rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw .invalidResponse
        }
    }

    func clearCache() {
        weeklyAnalysisCacheGeneration &+= 1
        cachedDailyInsight = nil
        cachedWeeklyAnalysis = nil
        cachedWorkoutRecommendation = nil
        Loggers.ai.info("ai.cache_cleared")
    }

    private func finishWeeklyAnalysisFlight(id: UUID) {
        guard weeklyAnalysisFlight?.id == id else { return }
        weeklyAnalysisFlight = nil
        isGeneratingWeeklyAnalysis = false
    }

    private func publishWeeklyAnalysis(
        _ analysis: WeeklyTrendAnalysis,
        error: AIServiceError? = nil,
        weekStart: Date,
        activityMode: ActivityTrackingMode,
        cacheGeneration: UInt64
    ) {
        guard isWeeklyAnalysisResultCurrent(
            weekStart: weekStart,
            activityMode: activityMode,
            cacheGeneration: cacheGeneration
        ) else { return }

        cachedWeeklyAnalysis = (weekStart, activityMode, analysis)
        lastError = error
        weeklyAnalysisError = error
    }

    private func isWeeklyAnalysisResultCurrent(
        weekStart: Date,
        activityMode: ActivityTrackingMode,
        cacheGeneration: UInt64
    ) -> Bool {
        let calendar = Calendar.current
        let currentDate = now()
        let currentWeekStart = calendar.dateInterval(of: .weekOfYear, for: currentDate)?.start ?? currentDate
        return cacheGeneration == weeklyAnalysisCacheGeneration
            && activityMode == ActivitySettings.current(userDefaults: userDefaults).activityMode
            && calendar.isDate(weekStart, equalTo: currentWeekStart, toGranularity: .weekOfYear)
    }

    /// Checks if a new day has started since last check, clearing stale cache if so.
    /// Call this on app foregrounding or before generating insights.
    func checkDayRolloverAndClearCache() {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now())

        if let lastSeen = lastSeenDay, !calendar.isDate(lastSeen, inSameDayAs: today) {
            clearCache()
            Loggers.ai.info("ai.day_rollover_cache_cleared", metadata: [
                "previousDay": lastSeen.ISO8601Format(),
                "newDay": today.ISO8601Format()
            ])
        }
        lastSeenDay = today
    }
}

private extension InsightService {

    /// Indicates reliability of activity data.
    /// - `reliable`: Data confirmed from HealthKit or recent SharedDataStore
    /// - `uncertain`: Both sources unavailable/stale; zero values may be false negatives
    enum DataConfidence {
        case reliable
        case uncertain
    }

    enum WeeklyFallbackReason: String {
        case noData
        case fetchError
        case guardrail
        case generationFailure
    }

    struct ActivityData {
        let steps: Int
        let goal: Int
        let distance: Double
        let floors: Int
        let calories: Int
        let goalMet: Bool
        let percentOfGoal: Int
        let unitName: String
        let confidence: DataConfidence
    }
    
    struct WeekActivityData {
        let summaries: [DailyStepSummary]
        let totalSteps: Int
        let averageSteps: Int
        let goalMetDays: Int
        let bestDay: DailyStepSummary?
        let worstDay: DailyStepSummary?
        let trend: TrendDirection
        let unitName: String
        let confidence: DataConfidence
    }

    func resolveSummaryGoals(_ summaries: [DailyStepSummary], fallbackGoal: Int) -> [DailyStepSummary] {
        summaries.map { summary in
            let resolvedGoal = goalService.goal(forDayContaining: summary.date) ?? fallbackGoal
            guard resolvedGoal != summary.goal else {
                return summary
            }
            return DailyStepSummary(
                date: summary.date,
                steps: summary.steps,
                distance: summary.distance,
                floors: summary.floors,
                calories: summary.calories,
                goal: resolvedGoal
            )
        }
    }
    
    func fetchTodayActivityData() async -> ActivityData {
        let settings = ActivitySettings.current(userDefaults: userDefaults)
        let syncEnabled = HealthKitSyncSettings.isEnabled(userDefaults: userDefaults)
        dataStore.refresh()
        let sharedData = dataStore.sharedData
        let liveGoal = goalService.currentGoal

        // Check if SharedDataStore has fresh data (non-nil, same-day, and not stale)
        let hasRecentSharedData = sharedData?.isStale == false

        // A stale snapshot is typically YESTERDAY's total surviving past midnight; merging
        // it into today would congratulate the user on steps they have not taken yet.
        // SmartNotificationService.fetchTodayProgress applies the same freshness gate.
        let liveSteps = hasRecentSharedData ? (sharedData?.todaySteps ?? 0) : 0

        if !syncEnabled {
            Loggers.sync.info("healthkit.fetch_skipped", metadata: [
                "reason": "sync_disabled",
                "scope": "insight_today"
            ])
            let confidence: DataConfidence = (liveSteps > 0 || hasRecentSharedData) ? .reliable : .uncertain
            return ActivityData(
                steps: liveSteps,
                goal: liveGoal,
                distance: 0,
                floors: 0,
                calories: 0,
                goalMet: liveGoal > 0 ? liveSteps >= liveGoal : false,
                percentOfGoal: liveGoal > 0 ? (liveSteps * 100) / liveGoal : 0,
                unitName: settings.activityMode.unitName,
                confidence: confidence
            )
        }

        let summaries: [DailyStepSummary]
        do {
            summaries = try await healthKitService.fetchDailySummaries(
                days: 1,
                activityMode: settings.activityMode,
                distanceMode: settings.distanceMode,
                manualStepLength: settings.manualStepLength,
                dailyGoal: goalService.currentGoal
            )
        } catch {
            Loggers.ai.error("ai.healthkit_daily_summaries_fetch_failed", metadata: [
                "error": error.localizedDescription
            ])
            summaries = []
        }

        guard let today = summaries.first else {
            // No HealthKit data - confidence depends on SharedDataStore freshness
            // If steps > 0 OR we have recent shared data, the data is reliable
            let confidence: DataConfidence = (liveSteps > 0 || hasRecentSharedData) ? .reliable : .uncertain
            return ActivityData(
                steps: liveSteps,
                goal: liveGoal,
                distance: 0,
                floors: 0,
                calories: 0,
                goalMet: liveGoal > 0 ? liveSteps >= liveGoal : false,
                percentOfGoal: liveGoal > 0 ? (liveSteps * 100) / liveGoal : 0,
                unitName: settings.activityMode.unitName,
                confidence: confidence
            )
        }

        // HealthKit returned data - this is reliable
        let resolvedSteps = max(liveSteps, today.steps)

        return ActivityData(
            steps: resolvedSteps,
            goal: liveGoal,
            distance: today.distance,
            floors: today.floors,
            calories: Int(today.calories),
            goalMet: liveGoal > 0 ? resolvedSteps >= liveGoal : false,
            percentOfGoal: liveGoal > 0 ? (resolvedSteps * 100) / liveGoal : 0,
            unitName: settings.activityMode.unitName,
            confidence: .reliable
        )
    }
    
    func fetchWeekActivityData() async throws -> WeekActivityData {
        let settings = ActivitySettings.current(userDefaults: userDefaults)
        guard HealthKitSyncSettings.isEnabled(userDefaults: userDefaults) else {
            Loggers.sync.info("healthkit.fetch_skipped", metadata: [
                "reason": "sync_disabled",
                "scope": "insight_week"
            ])
            return WeekActivityData(
                summaries: [],
                totalSteps: 0,
                averageSteps: 0,
                goalMetDays: 0,
                bestDay: nil,
                worstDay: nil,
                trend: .stable,
                unitName: settings.activityMode.unitName,
                confidence: .uncertain
            )
        }
        let rawSummaries = try await healthKitService.fetchDailySummaries(
            days: 7,
            activityMode: settings.activityMode,
            distanceMode: settings.distanceMode,
            manualStepLength: settings.manualStepLength,
            dailyGoal: goalService.currentGoal
        )
        let summaries = resolveSummaryGoals(rawSummaries, fallbackGoal: goalService.currentGoal)
        
        let totalSteps = summaries.reduce(0) { $0 + $1.steps }
        let averageSteps = summaries.isEmpty ? 0 : totalSteps / summaries.count
        let goalMetDays = summaries.count { $0.steps >= $0.goal }
        let bestDay = summaries.max(by: { $0.steps < $1.steps })
        let worstDay = summaries.min(by: { $0.steps < $1.steps })
        
        let trend = calculateTrend(summaries: summaries)
        let confidence: DataConfidence = summaries.isEmpty ? .uncertain : .reliable
        
        return WeekActivityData(
            summaries: summaries,
            totalSteps: totalSteps,
            averageSteps: averageSteps,
            goalMetDays: goalMetDays,
            bestDay: bestDay,
            worstDay: worstDay,
            trend: trend,
            unitName: settings.activityMode.unitName,
            confidence: confidence
        )
    }
    
    func fetchRecentActivityData(days: Int) async throws -> [DailyStepSummary] {
        guard HealthKitSyncSettings.isEnabled(userDefaults: userDefaults) else {
            Loggers.sync.info("healthkit.fetch_skipped", metadata: [
                "reason": "sync_disabled",
                "scope": "insight_recent"
            ])
            return []
        }
        let settings = ActivitySettings.current(userDefaults: userDefaults)
        let summaries = try await healthKitService.fetchDailySummaries(
            days: days,
            activityMode: settings.activityMode,
            distanceMode: settings.distanceMode,
            manualStepLength: settings.manualStepLength,
            dailyGoal: goalService.currentGoal
        )
        return resolveSummaryGoals(summaries, fallbackGoal: goalService.currentGoal)
    }

    func fallbackWeeklyAnalysis(reason: WeeklyFallbackReason) -> WeeklyTrendAnalysis {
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

    func fallbackWeeklyAnalysis(
        from data: WeekActivityData,
        reason: WeeklyFallbackReason
    ) -> WeeklyTrendAnalysis {
        guard !data.summaries.isEmpty else {
            return fallbackWeeklyAnalysis(reason: reason)
        }

        let unitLabel = data.unitName
        let validDays = max(data.summaries.count, 1)
        let consistencyPercent = (data.goalMetDays * 100) / validDays

        let trendSummary: String
        switch data.trend {
        case .increasing:
            trendSummary = Localization.format(
                "You are improving this week with %d%% goal consistency.",
                comment: "Weekly fallback summary for increasing trend",
                consistencyPercent
            )
        case .decreasing:
            trendSummary = Localization.format(
                "Your activity dropped this week, but you still logged %@ %@.",
                comment: "Weekly fallback summary for decreasing trend",
                data.totalSteps.formattedSteps,
                unitLabel
            )
        case .stable:
            trendSummary = Localization.format(
                "Your routine stayed stable with an average of %@ %@ per day.",
                comment: "Weekly fallback summary for stable trend",
                data.averageSteps.formattedSteps,
                unitLabel
            )
        }

        let observationPrefix: String
        switch reason {
        case .guardrail:
            observationPrefix = L10n.localized(
                "I used a safe summary based on your recorded history this week.",
                comment: "Weekly fallback prefix when AI content is blocked by guardrails"
            )
        case .generationFailure, .fetchError, .noData:
            observationPrefix = L10n.localized(
                "Here is a summary based on your latest recorded history.",
                comment: "Weekly fallback prefix when AI generation is unavailable"
            )
        }

        let bestDaySummary: String
        if let bestDay = data.bestDay {
            bestDaySummary = Localization.format(
                "Your strongest day was %@ with %@ %@.",
                comment: "Weekly fallback best day summary",
                bestDay.date.formatted(date: .abbreviated, time: .omitted),
                bestDay.steps.formattedSteps,
                unitLabel
            )
        } else {
            bestDaySummary = L10n.localized(
                "Your strongest day this week was above your average.",
                comment: "Weekly fallback best day summary when exact day is unavailable"
            )
        }

        let recommendation: String
        switch data.trend {
        case .increasing:
            recommendation = L10n.localized(
                "Keep this pace and repeat your best-day routine on one lower-activity day next week.",
                comment: "Weekly fallback recommendation for increasing trend"
            )
        case .decreasing:
            recommendation = L10n.localized(
                "Pick two days next week to match your average and recover consistency gradually.",
                comment: "Weekly fallback recommendation for decreasing trend"
            )
        case .stable:
            recommendation = L10n.localized(
                "Choose one day next week to target about 10% above your current average.",
                comment: "Weekly fallback recommendation for stable trend"
            )
        }

        return WeeklyTrendAnalysis(
            summary: trendSummary,
            trend: data.trend,
            observation: "\(observationPrefix) \(bestDaySummary)",
            recommendation: recommendation
        )
    }
    
    func calculateTrend(summaries: [DailyStepSummary]) -> TrendDirection {
        guard summaries.count >= 3 else { return .stable }
        
        let sortedByDate = summaries.sorted { $0.date < $1.date }
        let midpoint = sortedByDate.count / 2
        
        let firstHalf = sortedByDate.prefix(midpoint)
        let secondHalf = sortedByDate.suffix(midpoint)
        
        let firstAvg = firstHalf.isEmpty ? 0 : firstHalf.reduce(0) { $0 + $1.steps } / firstHalf.count
        let secondAvg = secondHalf.isEmpty ? 0 : secondHalf.reduce(0) { $0 + $1.steps } / secondHalf.count
        
        let percentChange = firstAvg > 0 ? ((secondAvg - firstAvg) * 100) / firstAvg : 0
        
        if percentChange > 10 {
            return .increasing
        } else if percentChange < -10 {
            return .decreasing
        } else {
            return .stable
        }
    }
    
    func buildDailyInsightPrompt(data: ActivityData) -> String {
        let unitLabel = data.unitName
        let unitLabelCapitalized = unitLabel.capitalized
        let languageInstruction = AppLanguage.promptInstruction()

        // Determine progress tier for context-appropriate messaging
        let progressTier: String
        if data.steps == 0 {
            progressTier = "NO_ACTIVITY (0 \(unitLabel) recorded)"
        } else if data.percentOfGoal < 25 {
            progressTier = "EARLY_START (under 25% of goal)"
        } else if data.percentOfGoal < 50 {
            progressTier = "BUILDING_MOMENTUM (25-49% of goal)"
        } else if data.percentOfGoal < 100 {
            progressTier = "GOOD_PROGRESS (50-99% of goal)"
        } else {
            progressTier = "GOAL_ACHIEVED (100%+ of goal)"
        }

        // Determine data reliability note for uncertain data
        let dataReliabilityNote: String
        switch data.confidence {
        case .reliable:
            dataReliabilityNote = ""
        case .uncertain:
            dataReliabilityNote = """

            DATA RELIABILITY WARNING:
            Activity data could not be fully verified (HealthKit unavailable or still syncing).
            If \(unitLabel) = 0, it may be because data hasn't loaded yet, NOT because the user is inactive.
            Phrase your response to acknowledge this uncertainty (e.g., "Once your data syncs..." or "Your activity will appear shortly...").
            """
        }

        return """
        Generate a daily fitness insight for this user:

        Language:
        - \(languageInstruction)

        Today's Activity:
        - \(unitLabelCapitalized): \(data.steps.formattedSteps) (Goal: \(data.goal.formattedSteps))
        - Progress: \(data.percentOfGoal)% of daily goal
        - Progress Tier: \(progressTier)
        - Goal Status: \(data.goalMet ? "ACHIEVED" : "NOT ACHIEVED")
        - Distance: \(Formatters.distanceString(meters: data.distance))
        - Floors climbed: \(data.floors)
        - Estimated calories: \(data.calories)\(dataReliabilityNote)

        CRITICAL GROUNDING RULES:
        1. ONLY reference achievements that are TRUE based on the data above.
        2. If \(unitLabel) = 0, acknowledge the day is just starting or activity hasn't been recorded yet.
        3. NEVER mention "first day of X \(unitLabel)" or any milestone unless the actual count meets that milestone.
        4. For NO_ACTIVITY or EARLY_START tiers, focus on encouragement to begin, not celebration.
        5. Match your tone to the Progress Tier - be supportive but honest.
        6. Keep it concise and actionable.
        """
    }
    
    func buildWeeklyAnalysisPrompt(data: WeekActivityData) -> String {
        let unitLabel = data.unitName
        let languageInstruction = AppLanguage.promptInstruction()
        let dailyBreakdown: String
        if data.summaries.isEmpty {
            dailyBreakdown = "No daily activity data available."
        } else {
            dailyBreakdown = data.summaries.map { summary in
                let status = summary.steps >= summary.goal ? "Goal Met" : "Below Goal"
                return "\(summary.date.formatted(date: .abbreviated, time: .omitted)): \(summary.steps.formattedSteps) \(unitLabel) (\(status))"
            }.joined(separator: "\n")
        }

        let dataReliabilityNote: String
        switch data.confidence {
        case .reliable:
            dataReliabilityNote = ""
        case .uncertain:
            dataReliabilityNote = """

            DATA RELIABILITY WARNING:
            Health activity data may be incomplete or unavailable (HealthKit sync disabled or still syncing).
            Avoid definitive statements about trends or performance; include gentle guidance to enable syncing.
            """
        }
        
        return """
        Analyze this week's fitness activity:

        Language:
        - \(languageInstruction)
        
        Weekly Summary:
        - Total \(unitLabel): \(data.totalSteps.formattedSteps)
        - Daily average: \(data.averageSteps.formattedSteps) \(unitLabel)
        - Goals achieved: \(data.goalMetDays)/\(max(data.summaries.count, 1)) days
        - Current trend: \(data.trend.rawValue)
        
        Daily Breakdown:
        \(dailyBreakdown)
        
        \(data.bestDay.map { "Best day: \($0.date.formatted(date: .abbreviated, time: .omitted)) with \($0.steps.formattedSteps) \(unitLabel)" } ?? "")
        \(data.worstDay.map { "Lowest day: \($0.date.formatted(date: .abbreviated, time: .omitted)) with \($0.steps.formattedSteps) \(unitLabel)" } ?? "")
        \(dataReliabilityNote)

        NON-MEDICAL SAFETY RULES:
        - Stay within activity coaching only (consistency, habits, routine planning).
        - Do not provide diagnosis, treatment, medication, injury, or disease guidance.
        - Avoid body image or weight-loss claims; keep advice practical and neutral.
        - If data is limited, acknowledge uncertainty and suggest simple next steps.

        Provide a concise weekly analysis with actionable recommendations.
        """
    }
    
    func buildWorkoutRecommendationPrompt(weekData: WeekActivityData, todayData: ActivityData, currentGoal: Int) -> String {
        let unitLabel = todayData.unitName
        let languageInstruction = AppLanguage.promptInstruction()
        let currentDate = now()
        let currentHour = Calendar.current.component(.hour, from: currentDate)
        let timeContext: String
        if currentHour < 12 {
            timeContext = "morning"
        } else if currentHour < 17 {
            timeContext = "afternoon"
        } else {
            timeContext = "evening"
        }
        
        let dayOfWeek = Calendar.current.component(.weekday, from: currentDate)
        let isWeekend = dayOfWeek == 1 || dayOfWeek == 7
        
        let dataReliabilityNote: String
        switch weekData.confidence {
        case .reliable:
            dataReliabilityNote = ""
        case .uncertain:
            dataReliabilityNote = """

            DATA RELIABILITY WARNING:
            Weekly activity data may be incomplete or unavailable. Avoid precise claims about trends and recommend enabling HealthKit sync.
            """
        }

        return """
        Recommend a workout for today based on this user's activity data:

        Language:
        - \(languageInstruction)
        
        Today's Progress:
        - \(unitLabel.capitalized) so far: \(todayData.steps.formattedSteps)
        - Goal: \(currentGoal.formattedSteps) \(unitLabel)
        - Progress: \(todayData.percentOfGoal)% complete
        - Distance: \(Formatters.distanceString(meters: todayData.distance))
        
        This Week's Context:
        - Weekly average: \(weekData.averageSteps.formattedSteps) \(unitLabel)/day
        - Goals achieved: \(weekData.goalMetDays)/\(max(weekData.summaries.count, 1)) days this week
        - Trend: \(weekData.trend.rawValue)
        
        Current Time Context:
        - Time of day: \(timeContext)
        - Day type: \(isWeekend ? "Weekend" : "Weekday")
        \(dataReliabilityNote)

        Provide a personalized workout recommendation.
        Consider their current progress, weekly patterns, and time of day.
        If they're behind on their goal, suggest something achievable.
        If they're ahead, suggest an appropriate challenge or recovery.
        """
    }

    func fallbackWorkoutRecommendation(
        weekData: WeekActivityData?,
        todayData: ActivityData,
        currentGoal: Int
    ) -> AIWorkoutRecommendation {
        let remaining = max(currentGoal - todayData.steps, 0)
        let weeklyAverage = weekData?.averageSteps ?? todayData.steps
        let goalMetDays = weekData?.goalMetDays ?? 0

        let intent: WorkoutIntent
        if todayData.percentOfGoal >= 100 || goalMetDays >= 5 {
            intent = .recover
        } else if remaining > max(2_500, currentGoal / 3) || weeklyAverage < Int(Double(currentGoal) * 0.75) {
            intent = .build
        } else if todayData.percentOfGoal < 35 {
            intent = .explore
        } else {
            intent = .maintain
        }

        let suggestedTarget = switch intent {
        case .recover:
            max(2_000, weeklyAverage / 3)
        case .maintain:
            max(2_500, min(remaining, currentGoal / 3))
        case .explore:
            max(3_000, min(remaining, weeklyAverage / 2))
        case .build:
            max(3_500, min(max(remaining, weeklyAverage / 2), currentGoal))
        }

        let boundedTarget = min(max(suggestedTarget, 1_500), 30_000)
        let roundedTarget = Int((Double(boundedTarget) / 250).rounded()) * 250
        let estimatedMinutes = min(max(Int(Double(roundedTarget) / 110), 15), 80)

        return AIWorkoutRecommendation(
            intent: intent,
            difficulty: fallbackWorkoutDifficulty(for: intent),
            rationale: intent.localizedDescription,
            targetSteps: roundedTarget,
            estimatedMinutes: estimatedMinutes,
            suggestedTimeOfDay: fallbackWorkoutTimeOfDay(now: now())
        )
    }

    func fallbackWorkoutDifficulty(for intent: WorkoutIntent) -> Int {
        switch intent {
        case .recover:
            return 1
        case .maintain:
            return 2
        case .explore:
            return 3
        case .build:
            return 4
        }
    }

    func fallbackWorkoutTimeOfDay(now: Date = .now, calendar: Calendar = .current) -> TimeOfDay {
        let hour = calendar.component(.hour, from: now)
        if hour < 12 { return .morning }
        if hour < 18 { return .afternoon }
        return .evening
    }
}

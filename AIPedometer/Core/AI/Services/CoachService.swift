import Foundation
import FoundationModels
import Observation

@MainActor
protocol CoachSessionProtocol: AnyObject {
    func streamResponse(to prompt: String) -> AsyncThrowingStream<String, any Error>
}

@MainActor
private final class LanguageModelCoachSession: CoachSessionProtocol {
    private let session: LanguageModelSession

    init(session: LanguageModelSession) {
        self.session = session
    }

    func streamResponse(to prompt: String) -> AsyncThrowingStream<String, any Error> {
        // Foundation Models stream emits full-content snapshots; keeping only the newest
        // snapshot avoids backlog growth if UI work briefly lags behind generation.
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { @MainActor [session] in
                do {
                    let stream = session.streamResponse(to: prompt)
                    for try await partialResponse in stream {
                        if Task.isCancelled {
                            continuation.finish(throwing: CancellationError())
                            return
                        }
                        continuation.yield(partialResponse.content)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }
}

struct ChatMessage: Identifiable, Equatable, Sendable {
    let id: UUID
    let role: Role
    let content: String
    let timestamp: Date
    let renderedContent: AttributedString?
    let terminalError: AIServiceError?
    
    enum Role: String, Sendable {
        case user
        case assistant
    }
    
    init(
        id: UUID = UUID(),
        role: Role,
        content: String,
        timestamp: Date = .now,
        renderedContent: AttributedString? = nil,
        terminalError: AIServiceError? = nil
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.timestamp = timestamp
        self.renderedContent = renderedContent
        self.terminalError = terminalError
    }
}

@MainActor
@Observable
final class CoachService {
    typealias SessionBuilder = @MainActor (_ tools: [any Tool], _ instructions: String) -> (any CoachSessionProtocol)?
    typealias LiveMarkdownRenderer = @Sendable (_ document: MarkdownDocument) -> AttributedString

    /// The one turn in flight. `response` owns it: a turn is retired by cancelling that task, so
    /// `Task.isCancelled` is its "am I still the current turn" check after every suspension.
    private struct Turn {
        let response: Task<Void, Never>
        var liveRender: Task<Void, Never>?
    }

    private let foundationModelsService: any FoundationModelsServiceProtocol
    private let healthKitService: any HealthKitServiceProtocol
    private let goalService: GoalService
    private let sessionBuilder: SessionBuilder
    private let liveMarkdownRenderer: LiveMarkdownRenderer
    private let now: @MainActor () -> Date

    @ObservationIgnored private var session: (any CoachSessionProtocol)?
    @ObservationIgnored private var completedMessageIDs: Set<UUID> = []
    /// Quoted turns the live session has not seen yet. Only a completed turn stays in its transcript,
    /// so every turn sends them again until one completes.
    @ObservationIgnored private var pendingReplay: String?
    @ObservationIgnored private var lastSentReplayBytes: Int?
    /// When the live session last received the user's Apple Health data; `nil` for a new session.
    @ObservationIgnored private var groundedAt: Date?

    private var turn: Turn?
    private(set) var messages: [ChatMessage] = []
    private(set) var currentStreamedContent = ""
    private(set) var currentStreamedRenderedContent = AttributedString()
    private(set) var lastError: AIServiceError?

    var isGenerating: Bool { turn != nil }

    /// Guardrail: live markdown rendering is intentionally capped.
    /// We always render the final message, but we avoid repeated heavy renders for very large streams.
    static let maxLiveMarkdownChars = 20_000
    /// Guardrail: for very large completions, skip final markdown parse/render to keep UI responsive.
    static let maxFinalMarkdownChars = 80_000
    /// Coalesce bursty token updates into fewer markdown renders.
    static let streamRenderDebounce = Duration.milliseconds(30)
    /// Days of Apple Health data sent with the first turn of a session.
    nonisolated static let groundingDays = HealthKitDataTool.defaultDays
    /// After this, the next turn carries fresh Apple Health data again.
    nonisolated static let groundingLifetime: TimeInterval = 30 * 60

    var suggestedQuestions: [String] {
        [
            L10n.localized("How did I do this week?", comment: "Suggested AI Coach question about weekly performance"),
            L10n.localized("What's my best day for walking?", comment: "Suggested AI Coach question about best walking day"),
            L10n.localized("Should I increase my goal?", comment: "Suggested AI Coach question about increasing goal"),
            L10n.localized("Create a plan to reach 10,000 steps", comment: "Suggested AI Coach question about creating a plan"),
            L10n.localized("Why am I not hitting my goals?", comment: "Suggested AI Coach question about missing goals")
        ]
    }

    init(
        foundationModelsService: any FoundationModelsServiceProtocol,
        healthKitService: any HealthKitServiceProtocol,
        goalService: GoalService,
        sessionBuilder: SessionBuilder? = nil,
        liveMarkdownRenderer: LiveMarkdownRenderer? = nil,
        now: @escaping @MainActor () -> Date = { .now }
    ) {
        self.now = now
        self.foundationModelsService = foundationModelsService
        self.healthKitService = healthKitService
        self.goalService = goalService
        self.sessionBuilder = sessionBuilder ?? { tools, instructions in
            let session = LanguageModelSession(
                tools: tools,
                instructions: instructions
            )
            return LanguageModelCoachSession(session: session)
        }
        self.liveMarkdownRenderer = liveMarkdownRenderer ?? { document in
            AIChatMarkdown.renderAttributedString(from: document)
        }

        startSession()
    }

    func send(message: String) async {
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !isGenerating else { return }
        // Self-heal after a live availability flip: the session is built at init/foreground,
        // but availability can become available while the app runs (2026-07-20 iOS 27 bug).
        if session == nil {
            refreshSession()
        }
        lastError = nil
        let userMessage = ChatMessage(role: .user, content: message)
        messages.append(userMessage)
        guard let session else {
            appendUnavailableReply()
            return
        }

        // Stored before this method suspends, so a second send in the same tick sees the turn.
        let response = Task { await respond(to: userMessage, in: session) }
        turn = Turn(response: response)
        await response.value
    }

    func clearConversation() {
        retireTurn()
        messages.removeAll()
        completedMessageIDs.removeAll()
        lastError = nil
        startSession()
        Loggers.ai.info("ai.coach_conversation_cleared")
    }

    /// Called on every app activation. A `LanguageModelSession` holds the conversation transcript, so
    /// rebuilding it here made a follow-up after backgrounding reach a model that had never seen the visible
    /// exchange. Keep a live session; build one only when there is none (the model just became available),
    /// and then clear the visible conversation, because the new session cannot see it.
    func refreshSession() {
        guard foundationModelsService.availability.isAvailable else {
            session = nil
            return
        }
        guard session == nil else { return }
        if !messages.isEmpty {
            retireTurn()
            lastError = nil
            Loggers.ai.info("ai.coach_conversation_cleared", metadata: ["reason": "session_replaced"])
        }
        startSession()
    }

    func retryLastMessage() async {
        guard !isGenerating,
              let lastUserIndex = messages.lastIndex(where: { $0.role == .user }) else { return }
        let lastUserMessage = messages[lastUserIndex]
        // A replacement model cannot see retained bubbles. Bound recent quoted excerpts;
        // retrying the same oversized history would fill the new context window again.
        let recent = Array(messages[..<lastUserIndex].filter { completedMessageIDs.contains($0.id) }.suffix(4))
        var replayBudget = 2_048
        if case .tokenLimitExceeded? = lastError, let lastSentReplayBytes {
            replayBudget = lastSentReplayBytes / 2
        }
        let replay = Self.replayContext(of: recent, maximumBytes: replayBudget)

        messages.removeSubrange(lastUserIndex...)
        startSession(replaying: replay == nil ? [] : recent)
        pendingReplay = replay
        await send(message: lastUserMessage.content)
    }

    /// The only place a model session is built. A new session has seen none of the bubbles, so they
    /// all go with the old one, except the turns about to be replayed to it.
    private func startSession(replaying turns: [ChatMessage] = []) {
        pendingReplay = nil
        groundedAt = nil
        guard foundationModelsService.availability.isAvailable else {
            session = nil
            return
        }
        messages = turns

        let tools: [any Tool] = [
            HealthKitDataTool(healthKitService: healthKitService, goalService: goalService),
            GoalDataTool(goalService: goalService),
            StreakDataTool()
        ]
        session = sessionBuilder(tools, Self.coachInstructions())
    }

    /// Ends the current turn, finished or not. Cancelling is what tells a suspended turn that it lost.
    private func retireTurn() {
        turn?.response.cancel()
        turn?.liveRender?.cancel()
        turn = nil
        currentStreamedContent = ""
        currentStreamedRenderedContent = AttributedString()
    }

    private func respond(to userMessage: ChatMessage, in session: any CoachSessionProtocol) async {
        // Retired before it started, e.g. cleared in the same tick.
        guard !Task.isCancelled else { return }
        defer {
            if !Task.isCancelled {
                retireTurn()
            }
        }

        let requestTime = now()
        guard let prepared = await preparePrompt(for: userMessage.content, requestTime: requestTime) else { return }
        let (snapshots, snapshotInput) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .bufferingNewest(1))
        turn?.liveRender = liveRender(snapshots)

        var fullResponse = ""
        do {
            try await consumeStream(
                from: session,
                prompt: prepared.prompt,
                snapshotInput: snapshotInput,
                fullResponse: &fullResponse
            )
            guard !Task.isCancelled else { return }
            await finalizeResponse(
                userMessage: userMessage,
                fullResponse: fullResponse,
                groundsTurn: prepared.groundsTurn,
                requestTime: requestTime
            )
        } catch {
            await handleFailure(error, fullResponse: fullResponse)
        }
    }

    private func preparePrompt(for message: String, requestTime: Date) async -> (prompt: String, groundsTurn: Bool)? {
        // The on-device model decides on its own whether to call a tool, and in practice it often asks
        // the user for the data instead. Sending the data with the turn grounds the answer regardless.
        let groundsTurn = Self.needsGrounding(lastGroundedAt: groundedAt, now: requestTime)
            || Self.asksAboutHealthData(message)
        var prompt = message
        if groundsTurn {
            let context = await activityContext()
            guard !Task.isCancelled else { return nil }
            prompt = Self.groundedPrompt(message: message, activityContext: context, now: requestTime)
        }
        lastSentReplayBytes = pendingReplay?.utf8.count
        if let pendingReplay {
            prompt = "\(pendingReplay)\n\n\(prompt)"
        }
        return (prompt, groundsTurn)
    }

    private func consumeStream(
        from session: any CoachSessionProtocol,
        prompt: String,
        snapshotInput: AsyncStream<String>.Continuation,
        fullResponse: inout String
    ) async throws {
        var exceededLiveMarkdownLimit = false
        for try await newContent in session.streamResponse(to: prompt) {
            guard !Task.isCancelled else { return }
            guard newContent != fullResponse else { continue }
            fullResponse = newContent
            currentStreamedContent = newContent

            if exceededLiveMarkdownLimit {
                continue
            }
            if AIChatMarkdown.fitsLiveMarkdownLimit(newContent, limit: Self.maxLiveMarkdownChars) {
                snapshotInput.yield(newContent)
            } else {
                // Stop burning CPU during stream; show plain text and render once at the end.
                exceededLiveMarkdownLimit = true
                turn?.liveRender?.cancel()
                currentStreamedRenderedContent = AttributedString()
            }
        }
    }

    private func finalizeResponse(
        userMessage: ChatMessage,
        fullResponse: String,
        groundsTurn: Bool,
        requestTime: Date
    ) async {
        guard !fullResponse.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let mappedError = AIServiceError.invalidResponse
            lastError = mappedError
            appendReply(mappedError.localizedDescription)
            Loggers.ai.error("ai.coach_response_empty", metadata: [
                "error": mappedError.logDescription
            ])
            return
        }

        let finalAttributed = await renderFinal(fullResponse)
        guard !Task.isCancelled else { return }

        let assistantMessage = ChatMessage(
            role: .assistant,
            content: fullResponse,
            renderedContent: finalAttributed
        )
        messages.append(assistantMessage)
        completedMessageIDs.insert(userMessage.id)
        completedMessageIDs.insert(assistantMessage.id)
        // Only a completed turn stays in the transcript; a failed one is rolled back with its data.
        pendingReplay = nil
        if groundsTurn {
            groundedAt = requestTime
        }

        Loggers.ai.info("ai.coach_response_completed", metadata: [
            "message_length": "\(fullResponse.count)"
        ])
    }

    private func handleFailure(_ error: any Error, fullResponse: String) async {
        if error is CancellationError || Task.isCancelled {
            return
        }

        let mappedError = Self.mapError(error)
        lastError = mappedError

        let hasPartialResponse = !fullResponse.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasPartialResponse && shouldPreservePartialResponse(for: mappedError) {
            let finalAttributed = await renderFinal(fullResponse)
            guard !Task.isCancelled else { return }

            appendReply(fullResponse, renderedContent: finalAttributed, terminalError: mappedError)
            Loggers.ai.error("ai.coach_response_partial", metadata: [
                "error": mappedError.logDescription,
                "message_length": "\(fullResponse.count)"
            ])
            return
        }

        appendReply(mappedError.localizedDescription)
        Loggers.ai.error("ai.coach_response_failed", metadata: [
            "error": mappedError.logDescription
        ])
    }

    private func appendReply(
        _ content: String,
        renderedContent: AttributedString? = nil,
        terminalError: AIServiceError? = nil
    ) {
        messages.append(ChatMessage(
            role: .assistant,
            content: content,
            renderedContent: renderedContent,
            terminalError: terminalError
        ))
    }

    private func appendUnavailableReply() {
        if let reason = foundationModelsService.availability.unavailabilityReason {
            let error = AIServiceError.modelUnavailable(reason)
            lastError = error
            appendReply(error.localizedDescription)
            return
        }
        lastError = .sessionNotConfigured
        appendReply(L10n.localized(
            "I'm sorry, I'm not available right now. Please try again later.",
            comment: "AI Coach fallback response when the model session is unavailable"
        ))
    }

    /// Renders the newest snapshot while the turn streams. Cancelling discards a render in flight.
    private func liveRender(_ snapshots: AsyncStream<String>) -> Task<Void, Never> {
        let renderer = liveMarkdownRenderer
        return Task { [weak self] in
            for await snapshot in snapshots {
                try? await Task.sleep(for: Self.streamRenderDebounce)
                guard !Task.isCancelled else { return }
                let attributed = await Self.render(snapshot, signpost: "CoachLiveMarkdownRender", with: renderer)
                guard !Task.isCancelled else { return }
                self?.currentStreamedRenderedContent = attributed
            }
        }
    }

    private func renderFinal(_ response: String) async -> AttributedString {
        guard response.count <= Self.maxFinalMarkdownChars else { return AttributedString(response) }
        return await Self.render(response, signpost: "CoachFinalMarkdownRender", with: liveMarkdownRenderer)
    }

    /// Off the main actor, inheriting the caller's cancellation.
    @concurrent
    private nonisolated static func render(
        _ markdown: String,
        signpost: StaticString,
        with renderer: LiveMarkdownRenderer
    ) async -> AttributedString {
        let state = Signposts.ai.begin(signpost)
        defer { Signposts.ai.end(signpost, state) }
        guard let document = try? AIChatMarkdown.parseDocument(from: markdown) else {
            return AttributedString(markdown)
        }
        return renderer(document)
    }

    private static func replayContext(of turns: [ChatMessage], maximumBytes: Int) -> String? {
        let header = "Earlier completed conversation (recent quoted excerpts; older or longer content may be omitted):\n"
        guard !turns.isEmpty else { return nil }
        let roleBytes = turns.reduce(0) { $0 + $1.role.rawValue.utf8.count + 2 }
        let contentBudget = maximumBytes - header.utf8.count - roleBytes - (turns.count - 1)
        let quoteBudget = contentBudget / turns.count
        guard quoteBudget >= 2 else { return nil }
        let quoted = turns.map { message in
            // Clip complete Characters before quoting, preserving Unicode and escaped boundaries.
            var excerpt = String(message.content.prefix(quoteBudget))
            var quoted = String(reflecting: excerpt)
            while quoted.utf8.count > quoteBudget {
                excerpt = String(excerpt.prefix(excerpt.count / 2))
                quoted = String(reflecting: excerpt)
            }
            return "\(message.role.rawValue): \(quoted)"
        }
        return header + quoted.joined(separator: "\n")
    }

    /// The same text the tools return, so the model reads one format whether the data came with the
    /// turn or from a tool call it made.
    private func activityContext() async -> String {
        var parts: [String] = []
        do {
            parts.append(try await HealthKitDataTool(healthKitService: healthKitService, goalService: goalService)
                .call(arguments: .init(days: Self.groundingDays)))
        } catch {
            Loggers.ai.error("ai.coach_grounding_failed", metadata: ["error": error.localizedDescription])
            parts.append(L10n.localized(
                "Apple Health data could not be read right now.",
                comment: "AI Coach prompt line when reading Apple Health fails; the model may quote it to the user"
            ))
        }
        if let goal = try? await GoalDataTool(goalService: goalService).call(arguments: .init()) {
            parts.append(goal)
        }
        if let streak = try? await StreakDataTool().call(arguments: .init()) {
            parts.append(streak)
        }
        return parts.joined(separator: "\n")
    }

    private func shouldPreservePartialResponse(for error: AIServiceError) -> Bool {
        switch error {
        case .generationFailed, .tokenLimitExceeded:
            return true
        case .sessionNotConfigured, .modelUnavailable, .guardrailViolation, .invalidResponse:
            return false
        }
    }

    static func mapError(_ error: any Error) -> AIServiceError {
        if let aiError = error as? AIServiceError {
            return aiError
        }

        return AIServiceError.fromFoundationModels(error) ?? .generationFailed(underlying: error.localizedDescription)
    }
}

extension CoachService {
    nonisolated static func needsGrounding(lastGroundedAt: Date?, now: Date) -> Bool {
        guard let lastGroundedAt else { return true }
        return now.timeIntervalSince(lastGroundedAt) >= groundingLifetime
            || !Calendar.current.isDate(lastGroundedAt, inSameDayAs: now)
    }

    /// A request to look at Apple Health gets the data again with it: answering from an earlier turn's
    /// block, the model sometimes still claimed it could not access Health.
    nonisolated static func asksAboutHealthData(_ message: String) -> Bool {
        message.contains(/(?i)\b(sa[úu]de|health|healthkit)\b/)
    }

    /// Headings are localized: the model quotes them back to the user, so they must read in the user's
    /// language like the tool output they introduce.
    nonisolated static func groundedPrompt(message: String, activityContext: String, now: Date) -> String {
        let dataHeading = Localization.format(
            "Your Apple Health data, read by the app just now (%@):",
            comment: "AI Coach prompt heading before the user's Apple Health data; the model may quote it to the user",
            now.formatted(date: .complete, time: .shortened)
        )
        let messageHeading = L10n.localized(
            "User message:",
            comment: "AI Coach prompt heading before the user's own message"
        )
        return "\(dataHeading)\n\(activityContext)\n\n\(messageHeading)\n\(message)"
    }

    nonisolated static func coachInstructions(
        languageInstruction: String = AppLanguage.promptInstruction()
    ) -> String {
        """
        You are a supportive, encouraging fitness coach helping users achieve their walking and step goals.
        
        Language:
        - \(languageInstruction)
        
        Your personality:
        - Warm, friendly, and motivating
        - Concise but helpful (keep responses under 150 words unless detailed info is requested)
        - Celebrate achievements, no matter how small
        - Focus on progress, not perfection
        
        Apple Health data:
        - The app reads the user's Apple Health data for you. A message can begin with that data (the latest days, goal and streak); base your answer on it and quote the numbers that matter
        - When the user asks you to check, search or look at Apple Health, answer from that data
        - For a period that data does not cover, call fetchActivityData; if the user names no period, use 7 days
        - Never ask the user for their steps, active days, distance, goal or streak, and never say you cannot access Apple Health or HealthKit
        - If the data or a tool reports "HealthKit Sync is Off" or no activity data, clearly explain data is unavailable and suggest enabling HealthKit Sync in Settings; do not invent numbers or trends

        Guidelines:
        - Personalize recommendations based on their data and patterns
        - Suggest achievable, incremental improvements (5-10% increases)
        - Focus on walking, running, step counting, and general fitness
        - Report distances in the units the data uses

        IMPORTANT RESTRICTIONS:
        - Never provide medical advice - always recommend consulting a doctor for health concerns
        - Never discuss weight loss in specific terms
        - Never make claims about specific health outcomes
        - If asked about medical conditions, politely redirect to consulting a healthcare professional
        
        When the user asks about their progress:
        1. Read the Apple Health data you were given, or call fetchActivityData, fetchGoalData and fetchStreakData when you have none
        2. Then provide personalized, data-driven advice
        """
    }
}

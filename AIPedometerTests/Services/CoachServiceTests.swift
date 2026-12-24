import Foundation
import Testing

@testable import AIPedometer

@Suite("CoachService Tests", .serialized)
@MainActor
struct CoachServiceTests {
    private static let messageHeading = L10n.localized("User message:", comment: "AI Coach prompt heading before the user's own message")

    @Test("Coach instructions carry the language directive and forbid inventing or asking for Health data")
    func coachInstructions() {
        let instruction = CoachService.coachInstructions(
            languageInstruction: "Respond in the user's app language: Portuguese (pt-BR)."
        )

        for required in [
            "Language:", "Portuguese (pt-BR)", "HealthKit Sync", "do not invent",
            "The app reads the user's Apple Health data for you", "Never ask the user",
            "never say you cannot access Apple Health"
        ] {
            #expect(instruction.contains(required))
        }
    }

    @Test("Retry gives a replacement session the conversation visible before the failed turn")
    func retryPreservesPriorConversation() async {
        let first = succeedOnce("Option one: a flat park. Option two: a steep hill.")
        let replacement = ScriptedCoachSession(["The second option is now easier."])
        let service = makeCoach(first, replacement)

        await service.send(message: "Give me two walking options")
        await service.send(message: "Make the second option easier")
        #expect(service.lastError != nil)
        await service.retryLastMessage()

        let retryPrompt = replacement.prompts.first ?? ""
        #expect(retryPrompt.contains("Give me two walking options"))
        #expect(retryPrompt.contains("Option one: a flat park. Option two: a steep hill."))
        #expect(retryPrompt.hasSuffix("Make the second option easier"))
        #expect(service.messages.count == 4)
        #expect(service.lastError == nil)
        await service.send(message: "What about option one?")
        #expect(replacement.prompts.last == "What about option one?")
    }

    @Test("A replay is not used up by a failed turn, so the next message still carries it")
    func replaySurvivesAFailedRetry() async {
        let replacement = ScriptedCoachSession { call, _ in
            call == 1 ? ([], .generationFailed(underlying: "planted")) : (["ok"], nil)
        }
        let service = makeCoach(succeedOnce("Option one: a flat park."), replacement)

        await service.send(message: "Give me two walking options")
        await service.send(message: "Make the second option easier")
        await service.retryLastMessage()
        await service.send(message: "And the first one?")

        #expect(replacement.prompts.count == 2)
        #expect(replacement.prompts.last?.contains("Option one: a flat park.") == true)
        #expect(replacement.prompts.last?.hasSuffix("And the first one?") == true)
    }

    @Test("Retry replays bounded recent context and shows only those turns", arguments: ["walking ", "ação 👩🏽‍💻 \"\n"])
    func retryBoundsLargeCompletedConversation(repeatedText: String) async {
        let original = contextWindow(successfulCalls: 3, response: "RECENT OPTION: " + String(repeating: repeatedText, count: 2_000))
        let replacement = contextWindow(maximumReplayBytes: 2_048, response: "Recovered")
        let service = makeCoach(original, replacement)
        for index in 1...3 { await service.send(message: "Question \(index)") }
        await service.send(message: "Make the recent option easier")
        #expect(service.lastError != nil)

        await service.retryLastMessage()

        #expect(service.lastError == nil)
        // Only the replayed turns (the last two) and the retried one stay visible.
        #expect(service.messages.count == 6)
        #expect(service.messages.first?.content == "Question 2")
        let prompt = replacement.prompts.first ?? ""
        #expect(replayBytes(in: prompt) <= 2_048)
        #expect(prompt.contains("RECENT OPTION:"))
        #expect(prompt.contains(Self.messageHeading))
        #expect(prompt.hasSuffix("Make the recent option easier"))
    }

    @Test("Repeated context-limit retries shrink the replay until it fits, or drop it with its bubbles")
    func retryShrinksReplayAfterRepeatedContextOverflow() async {
        let original = contextWindow(successfulCalls: 1, response: "RECENT OPTION: " + String(repeating: "walk ", count: 2_000))
        let replacement = contextWindow(maximumReplayBytes: 96, response: "Recovered")
        let service = makeCoach(original, replacement)
        await service.send(message: "Suggest a walking option")
        await service.send(message: "Make it easier")
        for _ in 0..<8 {
            guard service.lastError != nil else { break }
            await service.retryLastMessage()
        }

        #expect(service.lastError == nil)
        // 96 bytes cannot hold a quoted turn, so nothing was replayed and nothing older stays.
        #expect(service.messages.map(\.content) == ["Make it easier", "Recovered"])
        let sizes = replacement.prompts.map { replayBytes(in: $0) }
        #expect(sizes.count > 1)
        #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $0.0 > $0.1 })
        #expect(replacement.prompts.allSatisfy { $0.hasSuffix("Make it easier") })
        #expect(replacement.prompts.allSatisfy { $0.contains(Self.messageHeading) })
    }

    @Test("Foreground refresh keeps the live session so a follow-up turn keeps its context")
    func refreshSessionReusesExistingSession() async {
        let first = ScriptedCoachSession()
        let second = ScriptedCoachSession()
        let service = makeCoach(first, second)

        await service.send(message: "turno um")
        // What AppLifecycleCoordinator does on every activation.
        service.refreshSession()
        await service.send(message: "turno dois")

        #expect(first.prompts.count == 2)
        #expect(first.prompts.last == "turno dois")
        #expect(second.prompts.isEmpty)
        #expect(service.messages.count == 4)
    }

    @Test("A replacement session never shows bubbles it has not seen", arguments: [true, false])
    func replacementSessionDropsUnseenBubbles(refreshedOnForeground: Bool) async {
        let model = MockFoundationModelsService()
        let service = makeCoach(ScriptedCoachSession(), ScriptedCoachSession(["new"]), model: model)

        await service.send(message: "um")
        model.availability = .unavailable(reason: .modelNotReady)
        service.refreshSession()
        #expect(service.messages.count == 2)
        model.availability = .available
        if refreshedOnForeground {
            service.refreshSession()
            #expect(service.messages.isEmpty)
        }
        // Without a foreground refresh, `send` itself builds the replacement session.
        await service.send(message: "dois")

        #expect(service.messages.map(\.content) == ["dois", "new"])
    }

    @Test("A model that becomes available mid-run answers the next send and drops the unavailable exchange")
    func sendSelfHealsAfterAvailabilityFlip() async {
        let model = MockFoundationModelsService()
        model.availability = .unavailable(reason: .appleIntelligenceNotEnabled)
        let session = ScriptedCoachSession(["recovered response"])
        let service = makeCoach(session, model: model)

        await service.send(message: "oi")
        #expect(service.messages.last?.content == AIUnavailabilityReason.appleIntelligenceNotEnabled.userFacingMessage)
        if case .modelUnavailable(let reason) = service.lastError {
            #expect(reason == .appleIntelligenceNotEnabled)
        } else {
            Issue.record("Expected modelUnavailable error")
        }

        // 2026-07-20 iOS 27 bug: no foreground refresh runs, the next send must self-heal.
        model.availability = .available
        await service.send(message: "olá")

        #expect(session.prompts.count == 1)
        #expect(session.prompts.first?.hasSuffix("olá") == true)
        #expect(service.messages.map(\.content) == ["olá", "recovered response"])
        #expect(service.lastError == nil)
    }

    @Test("The first turn carries the user's Apple Health data; a follow-up in the same window does not")
    func firstTurnIsGroundedInHealthData() async {
        let healthKit = MockHealthKitService()
        healthKit.dailySummariesToReturn = [
            DailyStepSummary(date: .now, steps: 4_321, distance: 3_000, floors: 0, calories: 120, goal: 10_000)
        ]
        let session = ScriptedCoachSession()
        let service = makeCoach(session, healthKit: healthKit)

        await withHealthSyncOn {
            await service.send(message: "Pesquise no app health")
            await service.send(message: "e amanhã?")
        }

        #expect(session.prompts.count == 2)
        let first = session.prompts.first ?? ""
        #expect(first.contains(Self.messageHeading))
        #expect(first.contains(Formatters.stepCountString(4_321)))
        #expect(first.hasSuffix("Pesquise no app health"))
        #expect(healthKit.lastFetchDailySummariesArgs?.days == CoachService.groundingDays)
        #expect(session.prompts.last == "e amanhã?")
        // The user sees what they typed, never the data block.
        #expect(service.messages.first?.content == "Pesquise no app health")
    }

    @Test("Grounding is refreshed when it is stale and whenever the session is rebuilt")
    func groundingRefreshesWhenStaleOrRebuilt() async {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let session = ScriptedCoachSession()
        let service = makeCoach(session, now: { clock })

        await service.send(message: "um")
        clock = clock.addingTimeInterval(CoachService.groundingLifetime - 60)
        await service.send(message: "dois")
        clock = clock.addingTimeInterval(120)
        await service.send(message: "três")
        service.clearConversation()
        await service.send(message: "quatro")

        #expect(session.prompts.map { $0.contains(Self.messageHeading) } == [true, false, true, true])
    }

    @Test("A turn that asks about Apple Health carries fresh data even inside the grounding window",
          arguments: ["Pesquise no app health", "olha no Saúde", "check Apple Health", "HealthKit?"])
    func healthQuestionReGrounds(question: String) async {
        let session = ScriptedCoachSession()
        let service = makeCoach(session)

        await service.send(message: "Crie um plano")
        await service.send(message: question)
        await service.send(message: "e amanhã?")

        #expect(session.prompts.map { $0.contains(Self.messageHeading) } == [true, true, false])
    }

    @Test("When Apple Health cannot be read, the turn says so in the user's language")
    func groundingFailureIsLocalized() async {
        let healthKit = MockHealthKitService()
        healthKit.fetchDailySummariesHandler = { _ in throw CocoaError(.fileReadUnknown) }
        let session = ScriptedCoachSession()
        let service = makeCoach(session, healthKit: healthKit)

        await withHealthSyncOn {
            await service.send(message: "oi")
        }

        let expected = L10n.localized(
            "Apple Health data could not be read right now.",
            comment: "AI Coach prompt line when reading Apple Health fails; the model may quote it to the user"
        )
        #expect(session.prompts.first?.contains(expected) == true)
        #expect(session.prompts.first?.hasSuffix("oi") == true)
        #expect(L10n.localized(
            "Apple Health data could not be read right now.",
            locale: Locale(identifier: "pt-BR"),
            comment: "AI Coach prompt line when reading Apple Health fails; the model may quote it to the user"
        ) == "Não foi possível ler os dados do app Saúde agora.")
    }

    @Test("A turn that fails does not count as grounded, so the next turn carries the data")
    func failedTurnDoesNotConsumeGrounding() async {
        let session = ScriptedCoachSession { call, _ in
            call == 1 ? ([], .generationFailed(underlying: "planted")) : (["ok"], nil)
        }
        let service = makeCoach(session)

        await service.send(message: "um")
        await service.send(message: "dois")

        #expect(session.prompts.count == 2)
        #expect(session.prompts.allSatisfy { $0.contains(Self.messageHeading) })
    }

    @Test("Clearing while Apple Health is being read sends nothing to the model")
    func clearingDuringGroundingSendsNothing() async {
        let healthKit = MockHealthKitService()
        var release: CheckedContinuation<Void, Never>?
        healthKit.fetchDailySummariesHandler = { _ in
            await withCheckedContinuation { release = $0 }
            return []
        }
        let session = ScriptedCoachSession()
        let service = makeCoach(session, healthKit: healthKit)

        await withHealthSyncOn {
            let send = Task { await service.send(message: "oi") }
            await waitForCoach("Health read") { release != nil }
            service.clearConversation()
            release?.resume()
            await send.value
        }

        #expect(session.prompts.isEmpty)
        #expect(service.messages.isEmpty)
    }

    /// The grounding read honours the app's own HealthKit Sync switch in `.standard`, which an
    /// earlier UI run on the same simulator can leave off.
    private func withHealthSyncOn(_ body: () async -> Void) async {
        let key = AppConstants.UserDefaultsKeys.healthKitSyncEnabled
        let previous = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        await body()
        UserDefaults.standard.set(previous, forKey: key)
    }

    private func succeedOnce(_ response: String) -> ScriptedCoachSession {
        ScriptedCoachSession { call, _ in
            call == 1 ? ([response], nil) : ([], .generationFailed(underlying: "test failure"))
        }
    }

    /// Fails like a full context window: after `successfulCalls`, or when the replay is too large.
    private func contextWindow(
        successfulCalls: Int = .max,
        maximumReplayBytes: Int = .max,
        response: String
    ) -> ScriptedCoachSession {
        ScriptedCoachSession { call, prompt in
            call > successfulCalls || replayBytes(in: prompt) > maximumReplayBytes
                ? ([], .tokenLimitExceeded)
                : ([response], nil)
        }
    }
}

private func replayBytes(in prompt: String) -> Int {
    guard prompt.hasPrefix("Earlier completed conversation"),
          let boundary = prompt.range(of: "\n\n") else { return 0 }
    return prompt[..<boundary.lowerBound].utf8.count
}

/// Shared by both CoachService suites. Each call is answered by `reply`; `nil` leaves the stream
/// open in `open` for the test to drive.
@MainActor
final class ScriptedCoachSession: CoachSessionProtocol {
    typealias Reply = (chunks: [String], error: AIServiceError?)

    private let reply: (_ call: Int, _ prompt: String) -> Reply?
    private(set) var prompts: [String] = []
    private(set) var open: [AsyncThrowingStream<String, any Error>.Continuation] = []

    init(reply: @escaping (_ call: Int, _ prompt: String) -> Reply?) {
        self.reply = reply
    }

    convenience init(_ chunks: [String] = ["ok"], error: AIServiceError? = nil) {
        self.init { _, _ in (chunks, error) }
    }

    func streamResponse(to prompt: String) -> AsyncThrowingStream<String, any Error> {
        prompts.append(prompt)
        let (stream, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
        if let reply = reply(prompts.count, prompt) {
            for chunk in reply.chunks {
                continuation.yield(chunk)
            }
            continuation.finish(throwing: reply.error)
        } else {
            open.append(continuation)
        }
        return stream
    }
}

/// Builds a service whose n-th model session is `sessions[n]`; the last one repeats.
@MainActor
func makeCoach(
    _ sessions: ScriptedCoachSession...,
    model: MockFoundationModelsService = MockFoundationModelsService(),
    healthKit: MockHealthKitService = MockHealthKitService(),
    liveRenderer: CoachService.LiveMarkdownRenderer? = nil,
    now: @escaping @MainActor () -> Date = { .now }
) -> CoachService {
    var builds = 0
    return CoachService(
        foundationModelsService: model,
        healthKitService: healthKit,
        goalService: GoalService(persistence: PersistenceController(inMemory: true)),
        sessionBuilder: { _, _ in
            defer { builds += 1 }
            return sessions[min(builds, sessions.count - 1)]
        },
        liveMarkdownRenderer: liveRenderer,
        now: now
    )
}

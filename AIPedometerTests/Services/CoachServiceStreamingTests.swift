import Dispatch
import Foundation
import Testing

@testable import AIPedometer

@MainActor
@Suite("CoachService Streaming Tests")
struct CoachServiceStreamingTests {
    @Test("A second send in the same tick is ignored instead of swallowing the first")
    func secondSendInTheSameTickIsIgnored() async {
        let session = ScriptedCoachSession()
        let service = makeCoach(session)

        let first = Task { await service.send(message: "primeira") }
        let second = Task { await service.send(message: "segunda") }
        await first.value
        await second.value

        #expect(service.messages.map(\.content) == ["primeira", "ok"])
        #expect(session.prompts.count == 1)
    }

    @Test("Duplicate stream chunks are ignored and final content is preserved")
    func duplicateChunksDoNotBreakFinalMessage() async {
        let service = makeCoach(ScriptedCoachSession(["Oi", "Oi", "Oi **mundo**"]))

        await service.send(message: "fala")

        #expect(service.messages.count == 2)
        #expect(service.messages.last?.role == .assistant)
        #expect(service.messages.last?.content == "Oi **mundo**")
        #expect(service.lastError == nil)
    }

    @Test("Very large final responses skip expensive markdown final render")
    func largeFinalResponseUsesPlainAttributedStringGuardrail() async {
        let large = String(repeating: "**x**", count: (CoachService.maxFinalMarkdownChars / 5) + 64)
        let service = makeCoach(ScriptedCoachSession([large]))

        await service.send(message: "gera texto grande")

        #expect(service.messages.last?.content == large)
        #expect(service.messages.last?.renderedContent.map { String($0.characters) } == large)
    }

    @Test("A recoverable stream error keeps the partial answer; any other one replaces it", arguments: [
        (AIServiceError.generationFailed(underlying: "socket closed"), true),
        (AIServiceError.tokenLimitExceeded, true),
        (AIServiceError.guardrailViolation, false)
    ])
    func terminalStreamError(error: AIServiceError, keepsPartial: Bool) async {
        let service = makeCoach(ScriptedCoachSession(["Resposta **parcial**"], error: error))

        await service.send(message: "mensagem")

        #expect(service.messages.count == 2)
        let assistant = service.messages.last
        #expect(assistant?.role == .assistant)
        #expect(assistant?.content == (keepsPartial ? "Resposta **parcial**" : error.localizedDescription))
        #expect(assistant?.terminalError.map { AICoachErrorPresentationPolicy.isSameErrorKind($0, error) } == (keepsPartial ? true : nil))
        #expect(service.lastError.map { AICoachErrorPresentationPolicy.isSameErrorKind($0, error) } == true)
    }

    @Test("Empty stream appends invalid-response assistant fallback")
    func emptyStreamAppendsInvalidResponseFallback() async {
        let service = makeCoach(ScriptedCoachSession([]))

        await service.send(message: "mensagem")

        #expect(service.messages.count == 2)
        #expect(service.messages.last?.content == AIServiceError.invalidResponse.localizedDescription)
        #expect(service.messages.last?.terminalError == nil)
        #expect(service.lastError != nil)
    }

    @Test("Clearing mid-stream retires the turn at once, and nothing stale lands on later turns")
    func clearingMidStreamRetiresTheTurn() async {
        let session = ScriptedCoachSession { call, _ in call <= 3 ? nil : (["resposta final"], nil) }
        let service = makeCoach(session)

        for cycle in 1...3 {
            let send = Task { await service.send(message: "mensagem \(cycle)") }
            await waitForCoach("stream \(cycle)") { session.open.count == cycle }
            session.open[cycle - 1].yield("**parcial**")
            await waitForCoach("content \(cycle)") { !service.currentStreamedContent.isEmpty }
            #expect(service.isGenerating)

            service.clearConversation()

            #expect(!service.isGenerating)
            #expect(service.currentStreamedContent.isEmpty)
            await send.value
            #expect(service.messages.isEmpty)
            #expect(service.lastError == nil)
            #expect(String(service.currentStreamedRenderedContent.characters).isEmpty)
        }

        await service.send(message: "final")
        #expect(service.messages.map(\.content) == ["final", "resposta final"])
    }

    @Test("A retired turn that finishes late does not retire the turn that replaced it")
    func lateRetiredTurnLeavesTheNewTurnRunning() async {
        let session = ScriptedCoachSession { _, _ in nil }
        let service = makeCoach(session)

        let first = Task { await service.send(message: "primeira") }
        await waitForCoach("first stream") { session.open.count == 1 }
        service.clearConversation()
        let second = Task { await service.send(message: "segunda") }
        await first.value
        await waitForCoach("second stream") { session.open.count == 2 }
        #expect(service.isGenerating)

        session.open[1].yield("resposta final")
        session.open[1].finish()
        await second.value

        #expect(service.messages.map(\.content) == ["segunda", "resposta final"])
    }

    @Test("Service deallocates after clear to avoid streaming task retention cycles")
    func serviceDeallocatesAfterClear() async {
        let session = ScriptedCoachSession { _, _ in nil }
        var service: CoachService? = makeCoach(session)
        weak let weakService = service

        let send = Task { @MainActor [weak service] in
            await service?.send(message: "teste de release")
        }
        await waitForCoach("stream") { session.open.count == 1 }
        service?.clearConversation()
        await send.value
        service = nil
        await waitForCoach("release") { weakService == nil }

        #expect(weakService == nil)
    }

    @Test("A live render still in flight is discarded when the answer passes the live limit")
    func overLimitDiscardsRenderInFlight() async throws {
        let session = ScriptedCoachSession { _, _ in nil }
        let probe = BlockingMarkdownRendererProbe(blockedInvocationCount: 1)
        let service = makeCoach(session, liveRenderer: { probe.render($0) })
        let huge = String(repeating: "x", count: CoachService.maxLiveMarkdownChars + 1)

        let send = Task { await service.send(message: "grande") }
        await waitForCoach("stream") { session.open.count == 1 }
        session.open[0].yield("**cedo**")
        await probe.waitUntilInvocationStarts(1)
        session.open[0].yield(huge)
        await waitForCoach("huge chunk") { service.currentStreamedContent == huge }
        probe.release(invocation: 1)
        await probe.waitUntilInvocationFinishes(1)
        // The discarded result would have hopped back to the main actor by now.
        try await Task.sleep(for: .milliseconds(100))

        #expect(String(service.currentStreamedRenderedContent.characters).isEmpty)
        session.open[0].finish()
        await send.value
    }

    @Test("Stale final render completion does not cancel a newer stream pipeline")
    func staleFinalRenderDoesNotCancelNewStreamPipeline() async {
        let oldResponse = String(repeating: "x", count: CoachService.maxLiveMarkdownChars + 1)
        let session = ScriptedCoachSession { call, _ in call == 1 ? ([oldResponse], nil) : nil }
        let probe = BlockingMarkdownRendererProbe(blockedInvocationCount: 2)
        let service = makeCoach(session, liveRenderer: { probe.render($0) })

        let first = Task { await service.send(message: "primeira") }
        await probe.waitUntilInvocationStarts(1)
        service.clearConversation()
        let second = Task { await service.send(message: "segunda") }
        await waitForCoach("second stream") { session.open.count == 1 }
        session.open[0].yield("**nova**")
        await probe.waitUntilInvocationStarts(2)

        probe.release(invocation: 1)
        await first.value
        probe.release(invocation: 2)
        await waitForCoach("live render") { String(service.currentStreamedRenderedContent.characters) == "nova" }

        #expect(String(service.currentStreamedRenderedContent.characters) == "nova")
        session.open[0].finish()
        await second.value
    }

    @Test("Clearing cancels the final render in flight, for the retired turn and for its successor")
    func clearingCancelsFinalRender() async {
        let oldResponse = String(repeating: "a", count: CoachService.maxLiveMarkdownChars + 1)
        let newResponse = String(repeating: "b", count: CoachService.maxLiveMarkdownChars + 1)
        let session = ScriptedCoachSession { call, _ in ([call == 1 ? oldResponse : newResponse], nil) }
        let probe = BlockingMarkdownRendererProbe(blockedInvocationCount: 2)
        let service = makeCoach(session, liveRenderer: { probe.render($0) })

        let first = Task { await service.send(message: "primeira") }
        await probe.waitUntilInvocationStarts(1)
        service.clearConversation()
        let second = Task { await service.send(message: "segunda") }
        await probe.waitUntilInvocationStarts(2)

        probe.release(invocation: 1)
        await first.value
        #expect(probe.didObserveCancellation(for: 1) == true)

        service.clearConversation()
        probe.release(invocation: 2)
        await second.value

        #expect(probe.didObserveCancellation(for: 2) == true)
        #expect(service.messages.isEmpty)
        #expect(!service.isGenerating)
    }
}

@MainActor
func waitForCoach(_ what: String, until condition: () -> Bool) async {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(5))
    while !condition() {
        guard clock.now < deadline else {
            Issue.record("Timed out waiting for \(what)")
            return
        }
        await Task.yield()
    }
}

private final class BlockingMarkdownRendererProbe: @unchecked Sendable {
    private let lock = NSLock()
    private let releaseSemaphores: [DispatchSemaphore]
    private var invocationCount = 0
    private var releasedInvocations: Set<Int> = []
    private var cancellationByInvocation: [Int: Bool] = [:]

    init(blockedInvocationCount: Int) {
        releaseSemaphores = (0..<max(0, blockedInvocationCount)).map { _ in
            DispatchSemaphore(value: 0)
        }
    }

    func render(_ document: MarkdownDocument) -> AttributedString {
        let invocation = lock.withLock {
            invocationCount += 1
            return invocationCount
        }

        if invocation <= releaseSemaphores.count,
           releaseSemaphores[invocation - 1].wait(timeout: .now() + .seconds(5)) != .success {
            Issue.record("Timed out waiting to release markdown render invocation \(invocation)")
        }

        let wasCancelled = Task.isCancelled
        let rendered = AIChatMarkdown.renderAttributedString(from: document)
        lock.withLock {
            cancellationByInvocation[invocation] = wasCancelled
        }
        return rendered
    }

    func waitUntilInvocationStarts(_ target: Int, timeout: Duration = .seconds(5)) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)

        while lock.withLock({ invocationCount < target }) {
            if Task.isCancelled { return }
            guard clock.now < deadline else {
                Issue.record("Timed out waiting for markdown render invocation \(target)")
                release(invocation: target)
                return
            }
            await Task.yield()
        }
    }

    func waitUntilInvocationFinishes(_ target: Int, timeout: Duration = .seconds(5)) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)

        while lock.withLock({ cancellationByInvocation[target] == nil }) {
            if Task.isCancelled { return }
            guard clock.now < deadline else {
                Issue.record("Timed out waiting for markdown render invocation \(target) to finish")
                return
            }
            await Task.yield()
        }
    }

    func release(invocation: Int) {
        guard invocation > 0, invocation <= releaseSemaphores.count else { return }

        let shouldSignal = lock.withLock {
            releasedInvocations.insert(invocation).inserted
        }
        if shouldSignal {
            releaseSemaphores[invocation - 1].signal()
        }
    }

    func didObserveCancellation(for invocation: Int) -> Bool? {
        lock.withLock {
            cancellationByInvocation[invocation]
        }
    }
}

@Suite("AI Coach Error Presentation Policy Tests")
struct AICoachErrorPresentationPolicyTests {
    @Test("Shows global banner when there is no assistant message yet")
    func showsBannerWhenNoAssistantMessage() {
        let messages = [
            ChatMessage(role: .user, content: "u")
        ]

        let shouldShow = AICoachErrorPresentationPolicy.shouldShowGlobalErrorBanner(
            lastError: .generationFailed(underlying: "network"),
            messages: messages
        )
        #expect(shouldShow == true)
    }

    @Test("Hides global banner when last assistant has same terminal error kind")
    func hidesBannerWhenInlineErrorMatches() {
        let messages = [
            ChatMessage(role: .user, content: "u"),
            ChatMessage(
                role: .assistant,
                content: "partial",
                terminalError: .tokenLimitExceeded
            )
        ]

        let shouldShow = AICoachErrorPresentationPolicy.shouldShowGlobalErrorBanner(
            lastError: .tokenLimitExceeded,
            messages: messages
        )
        #expect(shouldShow == false)
    }

    @Test("generationFailed comparison ignores underlying reason")
    func generationFailedComparisonIgnoresUnderlyingReason() {
        #expect(
            AICoachErrorPresentationPolicy.isSameErrorKind(
                .generationFailed(underlying: "socket"),
                .generationFailed(underlying: "timeout")
            )
        )
    }

    @Test("Shows global banner when last assistant has no inline terminal error")
    func showsBannerWhenNoInlineError() {
        let messages = [
            ChatMessage(role: .user, content: "u"),
            ChatMessage(role: .assistant, content: "fallback")
        ]

        let shouldShow = AICoachErrorPresentationPolicy.shouldShowGlobalErrorBanner(
            lastError: .guardrailViolation,
            messages: messages
        )
        #expect(shouldShow == true)
    }

    @Test("Shows global banner when inline terminal error differs from last error")
    func showsBannerWhenInlineErrorDiffers() {
        let messages = [
            ChatMessage(role: .assistant, content: "partial", terminalError: .generationFailed(underlying: "socket"))
        ]

        let shouldShow = AICoachErrorPresentationPolicy.shouldShowGlobalErrorBanner(
            lastError: .guardrailViolation,
            messages: messages
        )
        #expect(shouldShow == true)
    }

    @Test("Model-unavailable comparison uses reason equality")
    func modelUnavailableComparisonUsesReason() {
        #expect(
            AICoachErrorPresentationPolicy.isSameErrorKind(
                .modelUnavailable(.modelNotReady),
                .modelUnavailable(.modelNotReady)
            )
        )
        #expect(
            !AICoachErrorPresentationPolicy.isSameErrorKind(
                .modelUnavailable(.modelNotReady),
                .modelUnavailable(.appleIntelligenceNotEnabled)
            )
        )
    }
}

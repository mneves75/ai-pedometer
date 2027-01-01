import Foundation
import FoundationModels
import Testing

@testable import AIPedometer

@Suite("AIServiceError Tests")
struct AIServiceErrorTests {
    @Test("Generation errors map identically in both AI services")
    @MainActor
    func generationErrorsMapIdentically() {
        let context = LanguageModelSession.GenerationError.Context(debugDescription: "test")
        let refusal = LanguageModelSession.GenerationError.Refusal(transcriptEntries: [])
        let cases: [(LanguageModelSession.GenerationError, ExpectedAIError)] = [
            (.exceededContextWindowSize(context), .tokenLimitExceeded),
            (.assetsUnavailable(context), .modelNotReady),
            (.guardrailViolation(context), .guardrailViolation),
            (.refusal(refusal, context), .guardrailViolation),
            (.unsupportedGuide(context), .invalidResponse),
            (.unsupportedLanguageOrLocale(context), .invalidResponse),
            (.decodingFailure(context), .invalidResponse),
            (.rateLimited(context), .retryableGenerationFailure),
            (.concurrentRequests(context), .retryableGenerationFailure)
        ]

        for (generationError, expected) in cases {
            let foundationError = FoundationModelsService.mapError(generationError)
            let coachError = CoachService.mapError(generationError)

            #expect(expected.matches(foundationError))
            #expect(expected.matches(coachError))
            #expect(foundationError.logDescription == coachError.logDescription)
        }
    }

    #if compiler(>=6.3)
    @Test("iOS 27 language model errors map like the GenerationError cases they replace")
    @MainActor
    func languageModelErrorsMapOnIOS27() {
        guard #available(iOS 27.0, *) else { return }
        let cases: [(any Error, ExpectedAIError)] = [
            (
                LanguageModelError.contextSizeExceeded(
                    .init(contextSize: 4_096, tokenCount: 5_000, debugDescription: "test")
                ),
                .tokenLimitExceeded
            ),
            (LanguageModelError.guardrailViolation(.init(debugDescription: "test")), .guardrailViolation),
            (LanguageModelError.refusal(.init(explanation: "test", debugDescription: "test")), .guardrailViolation),
            (
                LanguageModelError.unsupportedLanguageOrLocale(
                    .init(languageCode: .portuguese, debugDescription: "test")
                ),
                .invalidResponse
            ),
            (LanguageModelError.rateLimited(.init(resetDate: nil, debugDescription: "test")), .retryableGenerationFailure),
            (LanguageModelError.timeout(.init(debugDescription: "test")), .retryableGenerationFailure),
            (SystemLanguageModel.Error.assetsUnavailable(.init(debugDescription: "test")), .modelNotReady),
            (LanguageModelSession.Error.concurrentRequests, .retryableGenerationFailure),
            (GeneratedContent.ParsingError(rawContent: "{", debugDescription: "test"), .invalidResponse)
        ]

        for (error, expected) in cases {
            let foundationError = FoundationModelsService.mapError(error)
            let coachError = CoachService.mapError(error)

            #expect(expected.matches(foundationError), "\(error)")
            #expect(expected.matches(coachError), "\(error)")
        }
    }

    #endif

    @Test("Non-generation errors retain the generic fallback")
    @MainActor
    func nonGenerationErrorUsesGenericFallback() {
        let error = MappingProbeError()

        #expect(ExpectedAIError.genericGenerationFailure.matches(FoundationModelsService.mapError(error)))
        #expect(ExpectedAIError.genericGenerationFailure.matches(CoachService.mapError(error)))
    }

    @Test("Generation failed message hides the underlying error")
    func generationFailedMessageHidesUnderlyingError() {
        let message = AIServiceError.generationFailed(underlying: "Socket closed").localizedDescription
        #expect(!message.contains("Socket"))
    }

    @Test("Log description fingerprints underlying error")
    func logDescriptionFingerprintsUnderlyingError() {
        let error = AIServiceError.generationFailed(underlying: "Socket closed")
        let log = error.logDescription
        #expect(log.contains("AI generation failed"))
        #expect(log.contains("ref:"))
        #expect(!log.contains("Socket"))
    }
}

private struct MappingProbeError: Error, LocalizedError {
    var errorDescription: String? { "mapping probe" }
}

private enum ExpectedAIError {
    case tokenLimitExceeded
    case modelNotReady
    case guardrailViolation
    case invalidResponse
    case retryableGenerationFailure
    case genericGenerationFailure

    func matches(_ error: AIServiceError) -> Bool {
        switch (self, error) {
        case (.tokenLimitExceeded, .tokenLimitExceeded),
             (.guardrailViolation, .guardrailViolation),
             (.invalidResponse, .invalidResponse):
            true
        case (.modelNotReady, .modelUnavailable(.modelNotReady)):
            true
        case (.retryableGenerationFailure, .generationFailed(let underlying)):
            underlying == "Please try again in a moment"
        case (.genericGenerationFailure, .generationFailed(let underlying)):
            underlying == "mapping probe"
        default:
            false
        }
    }
}

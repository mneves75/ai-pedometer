import FoundationModels
import Testing

@testable import AIPedometer

@MainActor
struct FoundationModelsServiceTests {
    /// iOS changes the model's availability while the app runs. The app once kept the value from launch and told people
    /// to turn on Apple Intelligence when it already was.
    @Test("Availability follows the system without a relaunch, and decides whether the model is asked")
    func availabilityFollowsTheSystem() async {
        var system = SystemLanguageModel.Availability.available
        let service = FoundationModelsService(systemAvailability: { system })
        #expect(service.availability == .available)

        let changes: [(SystemLanguageModel.Availability, AIModelAvailability)] = [
            (.unavailable(.appleIntelligenceNotEnabled), .unavailable(reason: .appleIntelligenceNotEnabled)),
            (.unavailable(.modelNotReady), .unavailable(reason: .modelNotReady)),
            (.available, .available),
            (.unavailable(.deviceNotEligible), .unavailable(reason: .deviceNotEligible)),
        ]
        for (value, expected) in changes {
            system = value
            service.handleSystemAvailabilityChange()
            #expect(service.availability == expected)
        }

        await #expect(throws: AIServiceError.modelUnavailable(.deviceNotEligible)) {
            try await service.respond(to: "Hello", as: ModelSentence.self)
        }
    }
}

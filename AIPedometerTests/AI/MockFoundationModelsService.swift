import FoundationModels

@testable import AIPedometer

@MainActor
final class MockFoundationModelsService: FoundationModelsServiceProtocol {
    typealias Answer = Result<any Sendable, AIServiceError>

    var availability: AIModelAvailability = .available
    /// What the model does with a prompt.
    var model: @MainActor (_ prompt: String) async -> Answer = { _ in .failure(.sessionNotConfigured) }
    private(set) var prompts: [String] = []

    func respond<T: Generable>(to prompt: String, as type: T.Type) async throws(AIServiceError) -> T {
        prompts.append(prompt)
        guard let answer = try await model(prompt).get() as? T else { throw .invalidResponse }
        return answer
    }
}

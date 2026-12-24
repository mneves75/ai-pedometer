import Foundation
import FoundationModels
import Observation
import os

enum AIModelAvailability: Equatable, Sendable {
    case available
    case unavailable(reason: AIUnavailabilityReason)

    var isAvailable: Bool {
        self == .available
    }

    var unavailabilityReason: AIUnavailabilityReason? {
        if case .unavailable(let reason) = self { reason } else { nil }
    }
}

@MainActor
protocol FoundationModelsServiceProtocol: Sendable {
    var availability: AIModelAvailability { get }
    func respond<T: Generable>(to prompt: String, as type: T.Type) async throws(AIServiceError) -> T
}

extension FoundationModelsServiceProtocol {
    /// Only for step counting. Asked for ideas for someone who counts wheelchair pushes, the model answered nonsense
    /// in every trial, so those users get the app's own words.
    func canWrite(for mode: ActivityTrackingMode) -> Bool {
        mode == .steps && availability.isAvailable
    }

    /// Words the app can do without: nil when there is no model, it fails, or `usable` rejects what it wrote.
    func words<Words: Generable, Text>(
        for mode: ActivityTrackingMode,
        _ prompt: String,
        usable: (Words) -> Text?
    ) async -> Text? {
        guard canWrite(for: mode) else { return nil }
        // `respond` logs its failures.
        guard let words = try? await respond(to: prompt, as: Words.self) else { return nil }
        let text = usable(words)
        if text == nil {
            Loggers.ai.warning("ai.words_rejected", metadata: ["type": String(describing: Words.self)])
        }
        return text
    }
}

extension String {
    /// Model output the app can show: one trimmed paragraph of at most `limit` characters, without digits, because
    /// the app writes every number itself. Nil otherwise.
    func modelText(upTo limit: Int) -> String? {
        let text = trimmingCharacters(in: .whitespacesAndNewlines)
        let fits = (1...limit).contains(text.count) && !text.contains { $0.isNumber || $0.isNewline }
        return fits ? text : nil
    }
}

@MainActor
@Observable
final class FoundationModelsService: FoundationModelsServiceProtocol {
    private(set) var availability: AIModelAvailability

    private let systemAvailability: () -> SystemLanguageModel.Availability

    init(
        systemAvailability: @escaping () -> SystemLanguageModel.Availability = { SystemLanguageModel.default.availability }
    ) {
        self.systemAvailability = systemAvailability
        availability = Self.currentAvailability(systemAvailability)
        if Self.uiTestAvailability() == nil {
            startObservingSystemAvailability()
        }
    }

    // The OS value is not static: Apple Intelligence toggles, settings re-evaluation, and
    // model-asset downloads flip `SystemLanguageModel.availability` while the app is running
    // (proven on-device 2026-07-20, iOS 27: notEnabled → available without relaunch). The model
    // is Observation.Observable, so track it and re-publish through `refreshAvailability`;
    // snapshotting only at launch/foreground leaves the banner stuck on a stale reason.
    // The flag keeps re-arming single-flight: each fire disarms before the handler re-arms,
    // so direct handler calls (tests) can never accumulate registrations.
    private var isObservingSystemAvailability = false

    private func startObservingSystemAvailability() {
        guard !isObservingSystemAvailability else { return }
        isObservingSystemAvailability = true
        withObservationTracking {
            _ = SystemLanguageModel.default.availability
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isObservingSystemAvailability = false
                self.handleSystemAvailabilityChange()
            }
        }
    }

    func handleSystemAvailabilityChange() {
        refreshAvailability()
        startObservingSystemAvailability()
    }

    func refreshAvailability() {
        let updated = Self.currentAvailability(systemAvailability)
        if updated != availability {
            availability = updated
        }
    }

    /// UI tests never touch the real model. Unavailable unless a test asks for the "turned off" state.
    private static func uiTestAvailability() -> AIModelAvailability? {
        guard LaunchConfiguration.isUITesting else { return nil }
        return .unavailable(reason: LaunchFlag.aiDisabled.isOn ? .appleIntelligenceNotEnabled : .deviceNotEligible)
    }

    private static func currentAvailability(
        _ systemAvailability: () -> SystemLanguageModel.Availability
    ) -> AIModelAvailability {
        if let forced = uiTestAvailability() { return forced }
        let current = systemAvailability()
        // Public os_log on purpose: AppLogger redacts every metadata value by design, and this
        // device-state enum (no personal data) is the only signal that explained the iOS 27
        // stale-banner bug in a live syslog stream.
        os_log(.info, log: OSLog(subsystem: AppConstants.bundleIdentifier, category: "ai"),
               "ai.availability_check %{public}@", String(describing: current))
        guard case .unavailable(let systemReason) = current else { return .available }
        let reason: AIUnavailabilityReason = switch systemReason {
        case .deviceNotEligible: .deviceNotEligible
        case .appleIntelligenceNotEnabled: .appleIntelligenceNotEnabled
        case .modelNotReady: .modelNotReady
        @unknown default: .unknown
        }
        return .unavailable(reason: reason)
    }

    /// One answer from a fresh session.
    func respond<T: Generable>(to prompt: String, as type: T.Type) async throws(AIServiceError) -> T {
        if let reason = availability.unavailabilityReason {
            throw .modelUnavailable(reason)
        }
        let signpost = Signposts.ai.begin("ModelResponse")
        defer { Signposts.ai.end("ModelResponse", signpost) }
        do {
            let answer = try await LanguageModelSession(instructions: Self.instructions).respond(to: prompt, generating: type)
            Loggers.ai.info("ai.response_generated", metadata: ["type": String(describing: type)])
            return answer.content
        } catch {
            Loggers.ai.error("ai.response_failed", metadata: [
                "type": String(describing: type),
                "error": error.localizedDescription
            ])
            throw Self.mapError(error)
        }
    }

    private static var instructions: String {
        """
        \(AppLanguage.promptInstruction())
        You write short texts for a step counter app and speak to the person using it.
        Be plain, warm and concrete, like a friend. No slogans, no exclamation marks, no medical advice, no weight talk.
        Write no numbers, because the app shows them.
        """
    }

    static func mapError(_ error: any Error) -> AIServiceError {
        AIServiceError.fromFoundationModels(error) ?? .generationFailed(underlying: error.localizedDescription)
    }
}

import Foundation
import FoundationModels
import Observation

@Generable
struct ModelSentence: Sendable {
    @Guide(description: "One short sentence")
    let text: String
}

/// The one sentence of advice on the Dashboard and History cards.
///
/// The app writes every fact and number itself, so a model that is missing, slow or wrong costs nothing but the nicer
/// sentence: both methods then return the app's own.
@MainActor
@Observable
final class InsightService {
    @ObservationIgnored private let ai: any FoundationModelsServiceProtocol
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let suggestions = SingleFlightCache<String, String>()
    @ObservationIgnored private let recommendations = SingleFlightCache<String, String>()

    init(ai: any FoundationModelsServiceProtocol, now: @escaping @MainActor () -> Date = { .now }) {
        self.ai = ai
        self.now = now
    }

    /// - Parameter previous: The sentence on screen, when the user asked for another one.
    func suggestion(for stage: DailyStage, mode: ActivityTrackingMode, insteadOf previous: String?) async -> String {
        let prompt = "It is \(Self.moment(now())). \(stage.prompt)"
        return await sentence(prompt, mode, insteadOf: previous, from: suggestions) ?? stage.suggestion
    }

    /// - Parameter previous: The sentence on screen, when the user asked for another one.
    func recommendation(for recent: RecentActivity, insteadOf previous: String?) async -> String {
        let prompt = "\(recent.prompt) Suggest one practical thing to try next week."
        return await sentence(prompt, recent.mode, insteadOf: previous, from: recommendations) ?? recent.recommendation
    }

    /// The prompt changes whenever the advice should, so it is also the cache key.
    private func sentence(
        _ prompt: String,
        _ mode: ActivityTrackingMode,
        insteadOf previous: String?,
        from cache: SingleFlightCache<String, String>
    ) async -> String? {
        // Checked before the cache, which may hold a walking idea from before the user switched to pushes.
        guard ai.canWrite(for: mode) else { return nil }
        return await cache.answer(to: prompt, refresh: previous != nil) { [ai] in
            let another = previous.map { "\nSuggest something different from this: \($0)" } ?? ""
            return await ai.words(for: mode, prompt + another) { (sentence: ModelSentence) in
                sentence.text.modelText(upTo: 160)
            }
        }
    }

    /// For the model's prompt, so in English: "Thursday afternoon".
    private static func moment(_ date: Date) -> String {
        let part = switch Calendar.current.component(.hour, from: date) {
        case ..<12: "morning"
        case ..<18: "afternoon"
        default: "evening"
        }
        let weekday = date.formatted(.dateTime.weekday(.wide).locale(Locale(identifier: AppLanguage.englishLocaleIdentifier)))
        return "\(weekday) \(part)"
    }
}

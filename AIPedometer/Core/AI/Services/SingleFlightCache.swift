/// Keeps one answer to one question. Callers with the question being worked on share that work, and a new question
/// replaces both the work and the answer of the one before. Nil means the work found no answer: it is never kept, so
/// the next caller tries again.
@MainActor
final class SingleFlightCache<Question: Equatable, Answer: Sendable> {
    private enum State {
        case empty
        case working(Question, Task<Answer?, Never>)
        case answered(Question, Answer)
    }

    private var state = State.empty

    /// - Parameter refresh: Works again even when the question already has an answer.
    func answer(
        to question: Question,
        refresh: Bool = false,
        work: @escaping @MainActor () async -> Answer?
    ) async -> Answer? {
        switch state {
        case .working(question, let task):
            return await task.value
        case .answered(question, let answer) where !refresh:
            return answer
        case .working(_, let superseded):
            superseded.cancel()
        case .answered, .empty:
            break
        }

        // The work does not belong to the caller: a screen that goes away leaves the answer for its next visit.
        let task = Task { await work() }
        state = .working(question, task)
        let answer = await task.value
        if case .working(_, task) = state {
            state = answer.map { .answered(question, $0) } ?? .empty
        }
        return answer
    }
}

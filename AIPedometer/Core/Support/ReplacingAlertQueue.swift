import Observation

/// Holds at most one presented alert and queues distinct newer items so replacement errors are
/// shown sequentially instead of dropped by SwiftUI alert bindings or looping on duplicate IDs.
@Observable
@MainActor
final class ReplacingAlertQueue<Item: Identifiable> {
    private(set) var current: Item?
    private(set) var pending: [Item] = []
    private var isPromoting = false

    func enqueue(_ item: Item) {
        if current?.id == item.id || pending.contains(where: { $0.id == item.id }) {
            return
        }
        if current == nil && !isPromoting && pending.isEmpty {
            current = item
        } else {
            pending.append(item)
        }
    }

    /// Clears the visible alert, marks promotion pending when queued items remain, and returns the
    /// dismissed item plus whether another alert is waiting to be presented.
    @discardableResult
    func beginDismiss() -> (dismissed: Item?, hasPending: Bool) {
        let dismissed = current
        current = nil
        let hasPending = !pending.isEmpty
        isPromoting = hasPending
        return (dismissed, hasPending)
    }

    func promoteNextIfIdle() {
        isPromoting = false
        guard current == nil, !pending.isEmpty else { return }
        current = pending.removeFirst()
    }

    /// Dismisses the current alert, notifies the caller of the dismissed item, and schedules
    /// promotion of the next queued alert on the following main-actor turn.
    func dismiss(onDismissed: ((Item) -> Void)? = nil) {
        let result = beginDismiss()
        if let dismissed = result.dismissed {
            onDismissed?(dismissed)
        }
        if result.hasPending {
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.promoteNextIfIdle()
            }
        }
    }
}

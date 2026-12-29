import Foundation
import Testing

@testable import AIPedometer

@Suite("ReplacingAlertQueue Tests")
@MainActor
struct ReplacingAlertQueueTests {
    private struct AlertItem: Identifiable, Equatable {
        let id: Int
        let payload: String
    }

    @Test("Enqueues arriving during the dismissal promotion gap preserve FIFO order and reject duplicates")
    func enqueueDuringPromotionGapPreservesFIFOAndDeduplicates() {
        let queue = ReplacingAlertQueue<AlertItem>()
        let itemA = AlertItem(id: 1, payload: "A")
        let itemB = AlertItem(id: 2, payload: "B")
        let itemC = AlertItem(id: 3, payload: "C")

        queue.enqueue(itemA)
        queue.enqueue(itemB)
        let dismissed = queue.beginDismiss()
        #expect(dismissed.dismissed == itemA)
        #expect(dismissed.hasPending)
        #expect(queue.current == nil)

        // During the yield gap before B promotes, C must queue behind B and duplicate B must be rejected.
        queue.enqueue(itemC)
        queue.enqueue(AlertItem(id: 2, payload: "B-dup"))
        #expect(queue.current == nil)
        #expect(queue.pending == [itemB, itemC])

        queue.promoteNextIfIdle()
        #expect(queue.current == itemB)
        #expect(queue.pending == [itemC])

        let dismissedB = queue.beginDismiss()
        #expect(dismissedB.dismissed == itemB)
        #expect(dismissedB.hasPending)
        queue.promoteNextIfIdle()
        #expect(queue.current == itemC)
        #expect(queue.pending.isEmpty)
    }

    @Test("Randomized enqueue, dismiss, and delayed promotion interleavings preserve unique FIFO order")
    func randomizedSequencesPreserveUniqueFIFOOrder() {
        for seed: UInt64 in 1...40 {
            var rng = SeededGenerator(seed: seed)
            let queue = ReplacingAlertQueue<AlertItem>()
            var modelCurrent: AlertItem?
            var modelPending: [AlertItem] = []
            var modelPromoting = false

            for step in 0..<80 {
                let roll = rng.nextInt(in: 0...99)
                if roll < 55 {
                    let id = rng.nextInt(in: 0...6)
                    let item = AlertItem(id: id, payload: "s\(step)-id\(id)")
                    queue.enqueue(item)

                    if modelCurrent?.id != item.id && !modelPending.contains(where: { $0.id == item.id }) {
                        if modelCurrent == nil && !modelPromoting && modelPending.isEmpty {
                            modelCurrent = item
                        } else {
                            modelPending.append(item)
                        }
                    }
                } else if roll < 80 {
                    let result = queue.beginDismiss()
                    #expect(result.dismissed == modelCurrent)
                    #expect(result.hasPending == !modelPending.isEmpty)
                    modelCurrent = nil
                    modelPromoting = !modelPending.isEmpty
                    if rng.nextBool(probability: 0.4) {
                        queue.promoteNextIfIdle()
                        modelPromoting = false
                        if !modelPending.isEmpty {
                            modelCurrent = modelPending.removeFirst()
                        }
                    }
                } else {
                    queue.promoteNextIfIdle()
                    modelPromoting = false
                    if modelCurrent == nil && !modelPending.isEmpty {
                        modelCurrent = modelPending.removeFirst()
                    }
                }

                #expect(queue.current == modelCurrent)
                #expect(queue.pending == modelPending)

                let allIDs = ([queue.current].compactMap { $0 } + queue.pending).map(\.id)
                #expect(Set(allIDs).count == allIDs.count)
            }
        }
    }
}

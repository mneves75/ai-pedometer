import Foundation
import SwiftData
import Testing

@testable import AIPedometer

@Suite("Property: Workout Lifecycle")
@MainActor
struct WorkoutLifecyclePropertyTests {
    @Test("Random WorkoutStateMachine event sequences preserve invariants across 150 seeds")
    func workoutStateMachineRandomSequencesPreserveInvariants() {
        let types = WorkoutType.allCases
        let errors: [WorkoutError] = [.unableToStart, .unableToSave]

        for seed: UInt64 in 1...150 {
            var rng = SeededGenerator(seed: seed)
            let machine = WorkoutStateMachine()
            #expect(machine.state == .idle)

            for step in 0..<40 {
                let previous = machine.state
                let eventChoice = rng.nextInt(in: 0...7)
                let summary = WorkoutSummary(
                    type: rng.nextElement(from: types),
                    startTime: Date(timeIntervalSince1970: 1_000),
                    endTime: Date(timeIntervalSince1970: Double(1_010 + step)),
                    steps: rng.nextInt(in: 0...10_000),
                    distance: Double(rng.nextInt(in: 0...8_000)),
                    activeCalories: Double(rng.nextInt(in: 0...600))
                )

                switch eventChoice {
                case 0: machine.send(.start)
                case 1: machine.send(.prepared)
                case 2: machine.send(.pause)
                case 3: machine.send(.resume)
                case 4: machine.send(.finish(summary: summary))
                case 5: machine.send(.discard)
                case 6: machine.send(.reset)
                default: machine.send(.error(rng.nextElement(from: errors)))
                }

                // Terminal states (.completed / .failed) must never directly jump back to .active or .paused.
                switch (previous, machine.state) {
                case (.completed, .active), (.completed, .paused), (.completed, .preparing),
                     (.failed, .active), (.failed, .paused), (.failed, .preparing):
                    Issue.record("Seed \(seed) step \(step): terminal state \(previous) illegally transitioned to \(machine.state)")
                case (.active, .idle), (.paused, .idle):
                    if eventChoice == 6 {
                        Issue.record("Seed \(seed) step \(step): reset must not wipe active/paused state")
                    }
                default:
                    break
                }
            }
        }
    }

    @Test("Random WorkoutSessionController action schedules maintain single active session and monotonic elapsed time")
    func controllerRandomSchedulesPreserveSingleSessionInvariant() async throws {
        for seed: UInt64 in 1...25 {
            var rng = SeededGenerator(seed: seed)
            let persistence = PersistenceController(inMemory: true)
            let context = persistence.container.mainContext
            let metricsSource = MockMetricsSource()
            let liveActivity = MockLiveActivityManager()
            var now = Date(timeIntervalSince1970: 100_000)

            let controller = WorkoutSessionController(
                modelContext: context,
                healthKitService: WorkoutSessionHealthKitStub(),
                metricsSource: metricsSource,
                liveActivityManager: liveActivity,
                now: { now }
            )

            var lastActiveElapsed: TimeInterval = 0
            for _ in 0..<20 {
                now = now.addingTimeInterval(Double(rng.nextInt(in: 1...30)))
                metricsSource.snapshotToReturn = PedometerSnapshot(
                    steps: rng.nextInt(in: 0...500),
                    distance: Double(rng.nextInt(in: 0...400)),
                    floorsAscended: rng.nextInt(in: 0...5)
                )

                switch rng.nextInt(in: 0...5) {
                case 0:
                    await controller.startWorkout(type: rng.nextElement(from: WorkoutType.allCases), targetSteps: rng.nextBool() ? 3_000 : nil)
                    lastActiveElapsed = controller.elapsedTime
                case 1:
                    controller.pauseWorkout()
                case 2:
                    controller.resumeWorkout()
                case 3:
                    await controller.refreshMetrics()
                case 4:
                    await controller.finishWorkout()
                default:
                    await controller.discardWorkout()
                }

                #expect(controller.elapsedTime >= 0)
                if controller.isActive {
                    #expect(controller.elapsedTime >= lastActiveElapsed)
                    lastActiveElapsed = controller.elapsedTime
                }

                let openDescriptor = FetchDescriptor<WorkoutSession>(
                    predicate: #Predicate { $0.endTime == nil && $0.deletedAt == nil }
                )
                let openSessions = try context.fetch(openDescriptor)
                #expect(openSessions.count <= 1)
            }

            if controller.isActive {
                await controller.discardWorkout()
            }
        }
    }
}

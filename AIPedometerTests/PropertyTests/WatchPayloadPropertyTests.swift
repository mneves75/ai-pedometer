import Foundation
import Testing

@testable import AIPedometer

@Suite("Property: WatchPayload")
struct WatchPayloadPropertyTests {
    @Test("Negotiated snapshots retain every field across both Watch encodings")
    func negotiatedSnapshotRoundTrip() throws {
        let encoder = JSONEncoder()
        for seed: UInt64 in 1...80 {
            var rng = SeededGenerator(seed: seed)
            let steps = rng.nextInt(in: 0...2_000_000)
            let goal = rng.nextInt(in: 1...50_000)
            let now = Date(timeIntervalSince1970: Double(rng.nextInt(in: 1_700_000_000...1_850_000_000)))
            let payload = WatchPayload(
                senderID: UUID(), revision: rng.next(), todaySteps: steps, goalSteps: goal,
                goalProgress: Double(steps) / Double(goal), currentStreak: rng.nextInt(in: 0...400),
                lastUpdated: now, weeklySteps: (0..<Int(seed % 8)).map { _ in rng.nextInt(in: 0...2_000_000) },
                sentAt: now.addingTimeInterval(1), activityMode: rng.nextElement(from: ActivityTrackingMode.allCases)
            )
            let legacy = try payload.encoded(for: [:], encoder: encoder)
            let compact = try payload.encoded(for: WatchPayload.capabilities, encoder: encoder)
            #expect(WatchPayload.decode(from: legacy) == payload, "JSON seed \(seed)")
            #expect(WatchPayload.decode(from: compact) == payload, "Compact seed \(seed)")
            #expect(compact.count * 2 <= legacy.count, "Size budget for seed \(seed)")
        }
    }

    @Test("Only a due snapshot with neither delivery path available enters the durable queue")
    @MainActor
    func durableFallbackRequiresBothDeliveryFailures() {
        let last = Date(timeIntervalSince1970: 1_700_000_000)
        for mode in ActivityTrackingMode.allCases {
            for elapsed: TimeInterval in [0, 1, 599.9, 600, 601] {
                let due = WatchSyncService.shouldQueueDurableTransfer(
                    lastQueuedAt: last, lastQueuedMode: .steps, activityMode: mode,
                    now: last.addingTimeInterval(elapsed)
                )
                let expectedDue = mode != .steps || elapsed >= 600
                #expect(due == expectedDue)
                for context in [false, true] {
                    for message in [false, true] {
                        let transfer = WatchSyncService.shouldSendDurableUserInfoTransfer(
                            shouldQueueTransfer: due, contextUpdateSucceeded: context, sentReachableMessage: message
                        )
                        #expect(transfer == (expectedDue && !(context || message)))
                    }
                }
            }
        }
    }

    @Test("WatchPayload encodes and decodes across random field values and legacy key omissions")
    func jsonRoundTripAndLegacyDefaults() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for seed: UInt64 in 1...120 {
            var rng = SeededGenerator(seed: seed)
            let steps = rng.nextInt(in: 0...250_000)
            let goal = rng.nextInt(in: 1_000...50_000)
            let mode = rng.nextElement(from: ActivityTrackingMode.allCases)
            let weekly = (0..<rng.nextInt(in: 0...7)).map { _ in rng.nextInt(in: 0...40_000) }
            let now = Date(timeIntervalSince1970: Double(rng.nextInt(in: 1_700_000_000...1_850_000_000)))

            let payload = WatchPayload(
                senderID: rng.nextBool() ? UUID() : nil,
                revision: rng.nextBool() ? UInt64(rng.nextInt(in: 1...10_000)) : nil,
                todaySteps: steps,
                goalSteps: goal,
                goalProgress: Double(steps) / Double(goal),
                currentStreak: rng.nextInt(in: 0...400),
                lastUpdated: now,
                weeklySteps: weekly,
                sentAt: rng.nextBool() ? now.addingTimeInterval(Double(rng.nextInt(in: 0...120))) : nil,
                activityMode: mode
            )

            let encoded = try encoder.encode(payload)
            let decoded = try decoder.decode(WatchPayload.self, from: encoded)
            #expect(decoded.todaySteps == payload.todaySteps)
            #expect(decoded.goalSteps == payload.goalSteps)
            #expect(decoded.currentStreak == payload.currentStreak)
            #expect(decoded.weeklySteps == payload.weeklySteps)
            #expect(decoded.activityMode == payload.activityMode)
            #expect(decoded.senderID == payload.senderID)
            #expect(decoded.revision == payload.revision)

            // Unknown future activityMode must fall back to .steps rather than failing decode.
            var rawObject = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            rawObject["activityMode"] = "futureModeV9"
            rawObject.removeValue(forKey: "senderID")
            rawObject.removeValue(forKey: "revision")
            rawObject.removeValue(forKey: "sentAt")
            let mutatedData = try JSONSerialization.data(withJSONObject: rawObject)
            let legacyDecoded = try #require(WatchPayload.decode(from: mutatedData))
            #expect(legacyDecoded.activityMode == .steps)
            #expect(legacyDecoded.todaySteps == steps)
        }
    }

    @Test("WatchPayloadAcceptanceState enforces per-sender monotonic revisions and permanent retired sender rejection")
    func deliveryOrderingInvariantsAcrossRandomStreams() {
        for seed: UInt64 in 1...100 {
            var rng = SeededGenerator(seed: seed)
            var state = WatchPayloadAcceptanceState()
            let senders = [UUID(), UUID(), UUID()]
            var nextRev: [UUID: UInt64] = [:]
            var lastAccepted: [UUID: UInt64] = [:]
            var activeSender: UUID?
            var latestTime = Date.distantPast
            var globalTime = Date(timeIntervalSince1970: 1_750_000_000)

            for _ in 0..<50 {
                let sender = rng.nextElement(from: senders)

                // 30% chance to send a stale revision or out-of-order past timestamp.
                let isStaleCandidate = rng.nextBool(probability: 0.3)
                let rev: UInt64
                let sentAt: Date
                if isStaleCandidate {
                    let current = Int(nextRev[sender] ?? 1)
                    rev = UInt64(max(1, current - rng.nextInt(in: 0...3)))
                    sentAt = globalTime.addingTimeInterval(Double(-rng.nextInt(in: 1...500)))
                } else {
                    let next = (nextRev[sender] ?? 0) + 1
                    nextRev[sender] = next
                    rev = next
                    globalTime = globalTime.addingTimeInterval(Double(rng.nextInt(in: 1...300)))
                    sentAt = globalTime
                }

                let candidate = WatchPayload(
                    senderID: sender,
                    revision: rev,
                    todaySteps: Int(rev) * 10,
                    goalSteps: 10_000,
                    goalProgress: 0.1,
                    currentStreak: 1,
                    lastUpdated: sentAt,
                    weeklySteps: [],
                    sentAt: sentAt
                )

                let expected = sender == activeSender
                    ? rev > (lastAccepted[sender] ?? 0)
                    : lastAccepted[sender] == nil && sentAt > latestTime
                let accepted = state.accept(candidate)
                #expect(accepted == expected, "Seed \(seed), revision \(rev)")
                if expected {
                    lastAccepted[sender] = rev
                    activeSender = sender
                    latestTime = max(latestTime, sentAt)
                }
            }
        }
    }
}

import Foundation
import Testing

@testable import AIPedometer

@Suite("Property: WatchPayload")
struct WatchPayloadPropertyTests {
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
            var retired: Set<UUID> = []
            var acceptedTimestamps: [Date] = []
            var globalTime = Date(timeIntervalSince1970: 1_750_000_000)

            for _ in 0..<50 {
                let sender = rng.nextElement(from: senders)
                let previousSender = state.senderID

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

                let accepted = state.accept(candidate)
                if retired.contains(sender) {
                    #expect(!accepted)
                }
                if accepted {
                    if let previousSender, previousSender != sender {
                        retired.insert(previousSender)
                        if let prevMax = acceptedTimestamps.max() {
                            #expect(candidate.deliveryOrder >= prevMax)
                        }
                    }
                    acceptedTimestamps.append(candidate.deliveryOrder)
                }
            }
        }
    }
}

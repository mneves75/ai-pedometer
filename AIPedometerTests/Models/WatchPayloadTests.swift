import Foundation
import Testing

@testable import AIPedometer

struct WatchPayloadTests {
    @Test("Watch presentation uses the current day without changing delivery identity", arguments: [
        (0, 12_000, 12_000, 7, [4_000, 5_000, 12_000]),
        (0, 8_000, 8_000, 7, [4_000, 5_000, 8_000]),
        (1, 12_000, 0, 7, [5_000, 12_000, 0]),
        (1, 8_000, 0, 0, [5_000, 8_000, 0]),
        (2, 12_000, 0, 0, [12_000, 0, 0]),
        (3, 12_000, 0, 0, [0, 0, 0])
    ])
    func watchPresentationNormalizesDay(
        ageInDays: Int,
        steps: Int,
        expectedSteps: Int,
        expectedStreak: Int,
        expectedWeeklySteps: [Int]
    ) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let renderDate = Date(timeIntervalSince1970: 1_700_006_400)
        let lastUpdated = calendar.date(byAdding: .day, value: -ageInDays, to: renderDate) ?? renderDate
        let payload = WatchPayload(
            senderID: UUID(), revision: 42, todaySteps: steps, goalSteps: 10_000,
            goalProgress: Double(steps) / 10_000, currentStreak: 7,
            lastUpdated: lastUpdated, weeklySteps: [4_000, 5_000, steps], sentAt: lastUpdated,
            activityMode: .wheelchairPushes
        )

        let rendered = payload.normalizedForRendering(at: renderDate, calendar: calendar)

        #expect(rendered.todaySteps == expectedSteps)
        #expect(rendered.goalProgress == Double(expectedSteps) / 10_000)
        #expect(rendered.currentStreak == expectedStreak)
        #expect(rendered.goalSteps == payload.goalSteps)
        #expect(rendered.activityMode == payload.activityMode)
        #expect(rendered.senderID == payload.senderID)
        #expect(rendered.revision == payload.revision)
        #expect(rendered.deliveryOrder == payload.deliveryOrder)
        #expect(rendered.weeklySteps == expectedWeeklySteps)
    }

    private struct LegacyPayload: Encodable {
        let todaySteps: Int
        let goalSteps: Int
        let goalProgress: Double
        let currentStreak: Int
        let lastUpdated: Date
        let weeklySteps: [Int]
    }

    @Test
    func encodeAndDecodeRoundTrip() throws {
        let original = WatchPayload(
            todaySteps: 8_500,
            goalSteps: 10_000,
            goalProgress: 0.85,
            currentStreak: 7,
            lastUpdated: Date(timeIntervalSince1970: 1_700_000_000),
            weeklySteps: [5_000, 6_000, 7_000, 8_000, 9_000, 10_000, 8_500]
        )

        let encoder = JSONEncoder()
        let data = try encoder.encode(original)

        let decoded = WatchPayload.decode(from: data)

        #expect(decoded != nil)
        #expect(decoded?.todaySteps == 8_500)
        #expect(decoded?.goalSteps == 10_000)
        #expect(decoded?.goalProgress == 0.85)
        #expect(decoded?.currentStreak == 7)
        #expect(decoded?.weeklySteps.count == 7)
    }

    @Test
    func decodeFromNilReturnsNil() {
        let result = WatchPayload.decode(from: nil)
        #expect(result == nil)
    }

    @Test
    func decodeFromInvalidDataReturnsNil() {
        let invalidData = "not json".data(using: .utf8)
        let result = WatchPayload.decode(from: invalidData)
        #expect(result == nil)
    }

    @Test
    func placeholderHasExpectedDefaults() {
        let placeholder = WatchPayload.placeholder
        #expect(placeholder.todaySteps == 0)
        #expect(placeholder.goalSteps == 10_000)
        #expect(placeholder.goalProgress == 0)
        #expect(placeholder.currentStreak == 0)
        #expect(placeholder.weeklySteps.isEmpty)
    }

    @Test
    func transferKeyIsStable() {
        #expect(WatchPayload.transferKey == "payload")
    }

    @Test
    func handlesEmptyWeeklySteps() throws {
        let payload = WatchPayload(
            todaySteps: 1000,
            goalSteps: 10_000,
            goalProgress: 0.1,
            currentStreak: 0,
            lastUpdated: .now,
            weeklySteps: []
        )
        let data = try JSONEncoder().encode(payload)
        let decoded = WatchPayload.decode(from: data)
        #expect(decoded?.weeklySteps.isEmpty == true)
    }

    @Test
    func handlesLargeStepCounts() throws {
        let payload = WatchPayload(
            todaySteps: 100_000,
            goalSteps: 50_000,
            goalProgress: 2.0,
            currentStreak: 365,
            lastUpdated: .now,
            weeklySteps: Array(repeating: 15_000, count: 7)
        )
        let data = try JSONEncoder().encode(payload)
        let decoded = WatchPayload.decode(from: data)
        #expect(decoded?.todaySteps == 100_000)
        #expect(decoded?.goalProgress == 2.0)
    }

    @Test("Clamps hostile negative/oversized values, bounds weeklySteps, and rejects oversized WatchPayload data")
    func clampsHostileDecodedFieldsAndRejectsOversizedData() {
        let json = """
        {
          "todaySteps": -50,
          "goalSteps": 9223372036854775807,
          "goalProgress": -0.25,
          "currentStreak": -3,
          "lastUpdated": 0,
          "weeklySteps": [-1, 2, 3, 4, 5, 6, 7, 8, 9]
        }
        """
        let decoded = WatchPayload.decode(from: Data(json.utf8))
        #expect(decoded?.todaySteps == 0)
        #expect(decoded?.goalSteps == SharedStepData.maxDecodedCount)
        #expect(decoded?.goalProgress == 0)
        #expect(decoded?.currentStreak == 0)
        #expect(decoded?.weeklySteps == [0, 2, 3, 4, 5, 6, 7])

        let oversized = Data(repeating: 0x20, count: WatchPayload.maxEncodedPayloadBytes + 1)
        #expect(WatchPayload.decode(from: oversized) == nil)
    }

    @Test("Reversed delivery cannot replace the newest accepted payload")
    func reversedDeliveryIsRejected() {
        let senderID = UUID()
        let newer = WatchPayload(
            senderID: senderID,
            revision: 2,
            todaySteps: 2_000,
            goalSteps: 10_000,
            goalProgress: 0.2,
            currentStreak: 2,
            lastUpdated: Date(timeIntervalSince1970: 150),
            weeklySteps: [],
            sentAt: Date(timeIntervalSince1970: 200)
        )
        let older = WatchPayload(
            senderID: senderID,
            revision: 1,
            todaySteps: 1_000,
            goalSteps: 10_000,
            goalProgress: 0.1,
            currentStreak: 1,
            lastUpdated: Date(timeIntervalSince1970: 100),
            weeklySteps: [],
            sentAt: Date(timeIntervalSince1970: 100)
        )

        var state = WatchPayloadAcceptanceState()
        let acceptedNewer = state.accept(newer)
        let acceptedOlder = state.accept(older)
        #expect(acceptedNewer)
        #expect(!acceptedOlder)
    }

    @Test("A new delivery remains acceptable when the phone clock moves backward")
    func clockRollbackDoesNotLockOutWatchUpdates() {
        let senderID = UUID()
        let previous = WatchPayload(
            senderID: senderID,
            revision: 1,
            todaySteps: 1_000,
            goalSteps: 10_000,
            goalProgress: 0.1,
            currentStreak: 1,
            lastUpdated: Date(timeIntervalSince1970: 200),
            weeklySteps: [],
            sentAt: Date(timeIntervalSince1970: 200)
        )
        let deliveredAfterClockRollback = WatchPayload(
            senderID: senderID,
            revision: 2,
            todaySteps: 1_100,
            goalSteps: 10_000,
            goalProgress: 0.11,
            currentStreak: 1,
            lastUpdated: Date(timeIntervalSince1970: 100),
            weeklySteps: [],
            sentAt: Date(timeIntervalSince1970: 100)
        )

        var state = WatchPayloadAcceptanceState()
        let acceptedPrevious = state.accept(previous)
        let acceptedAfterRollback = state.accept(deliveredAfterClockRollback)
        #expect(acceptedPrevious)
        #expect(acceptedAfterRollback)
    }

    @Test("Legacy payload without sentAt still decodes and orders by lastUpdated")
    func legacyPayloadStillDecodes() throws {
        let legacy = LegacyPayload(
            todaySteps: 1_234,
            goalSteps: 10_000,
            goalProgress: 0.1234,
            currentStreak: 4,
            lastUpdated: Date(timeIntervalSince1970: 300),
            weeklySteps: [1, 2, 3]
        )
        let decoded = try #require(WatchPayload.decode(from: JSONEncoder().encode(legacy)))

        #expect(decoded.todaySteps == 1_234)
        #expect(decoded.sentAt == nil)
        #expect(decoded.deliveryOrder == legacy.lastUpdated)
        var state = WatchPayloadAcceptanceState()
        let acceptedLegacy = state.accept(decoded)
        #expect(acceptedLegacy)
    }

    @Test("Activity mode survives a payload round trip")
    func activityModeSurvivesRoundTrip() throws {
        // Wheelchair users saw "steps" on the watch because the payload had nowhere to carry the mode.
        let base = WatchPayload(
            todaySteps: 900,
            goalSteps: 2_000,
            goalProgress: 0.45,
            currentStreak: 3,
            lastUpdated: Date(timeIntervalSince1970: 400),
            weeklySteps: [900]
        )
        var object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as? [String: Any]
        )
        object["activityMode"] = "wheelchairPushes"
        let decoded = try #require(WatchPayload.decode(from: JSONSerialization.data(withJSONObject: object)))

        let reencoded = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any]
        )
        #expect(reencoded["activityMode"] as? String == "wheelchairPushes")
    }

    @Test("A payload from a phone that predates activity mode decodes as steps")
    func legacyPayloadDecodesAsSteps() throws {
        let legacy = LegacyPayload(
            todaySteps: 50,
            goalSteps: 10_000,
            goalProgress: 0.005,
            currentStreak: 0,
            lastUpdated: Date(timeIntervalSince1970: 500),
            weeklySteps: []
        )
        let decoded = try #require(WatchPayload.decode(from: JSONEncoder().encode(legacy)))
        #expect(decoded.activityMode == .steps)
    }

    @Test("Wheelchair pushes mode survives encoding")
    func wheelchairModeRoundTrips() throws {
        let payload = WatchPayload(
            todaySteps: 1_200,
            goalSteps: 2_000,
            goalProgress: 0.6,
            currentStreak: 5,
            lastUpdated: Date(timeIntervalSince1970: 600),
            weeklySteps: [1_200],
            sentAt: Date(timeIntervalSince1970: 601),
            activityMode: .wheelchairPushes
        )
        let decoded = try #require(WatchPayload.decode(from: JSONEncoder().encode(payload)))
        #expect(decoded.activityMode == .wheelchairPushes)
        #expect(decoded.sentAt == payload.sentAt)
        #expect(decoded.todaySteps == 1_200)
    }

    @Test("WatchPayload wire encoding stays readable by older watch builds expecting long keys")
    func encodedPayloadRemainsCompatibleWithOlderWatchReceivers() throws {
        struct PreviousWatchReceiverPayload: Decodable {
            let senderID: UUID?
            let revision: UInt64?
            let todaySteps: Int
            let goalSteps: Int
            let goalProgress: Double
            let currentStreak: Int
            let lastUpdated: Date
            let weeklySteps: [Int]
            let sentAt: Date?
            let activityMode: ActivityTrackingMode?
        }

        let sender = UUID(uuid: (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let original = WatchPayload(
            senderID: sender,
            revision: 42,
            todaySteps: 8_765,
            goalSteps: 10_000,
            goalProgress: 0.8765,
            currentStreak: 12,
            lastUpdated: now,
            weeklySteps: [7_000, 9_100, 10_250, 6_400, 11_200, 8_000, 8_765],
            sentAt: now,
            activityMode: .steps
        )
        let encoded = try original.encoded(for: [:], encoder: JSONEncoder())
        let decodedByPreviousWatch = try JSONDecoder().decode(PreviousWatchReceiverPayload.self, from: encoded)
        #expect(decodedByPreviousWatch.senderID == sender)
        #expect(decodedByPreviousWatch.revision == 42)
        #expect(decodedByPreviousWatch.todaySteps == 8_765)
        #expect(decodedByPreviousWatch.goalSteps == 10_000)
        #expect(decodedByPreviousWatch.weeklySteps == original.weeklySteps)
    }

    private var fullWeek: WatchPayload {
        WatchPayload(
            senderID: UUID(uuid: (0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15)),
            revision: 0x1234_5678_90AB_CDEF, todaySteps: 12_500, goalSteps: 10_000,
            goalProgress: 1.25, currentStreak: 4, lastUpdated: Date(timeIntervalSinceReferenceDate: 42.5),
            weeklySteps: [2_000, 10_000, 1_200, 13_000, 4_000, 6_000, 12_500],
            sentAt: Date(timeIntervalSinceReferenceDate: 43.25), activityMode: .wheelchairPushes
        )
    }

    @Test("Compact V1 has a stable byte layout and shares the JSON delivery order")
    func compactWireFormat() throws {
        let encoder = JSONEncoder()
        let legacy = try fullWeek.encoded(for: ["snapshot": "unknown"], encoder: encoder)
        let compact = try fullWeek.encoded(for: WatchPayload.capabilities, encoder: encoder)
        #expect(compact == Data([
            1, 1, 7, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
            239, 205, 171, 144, 120, 86, 52, 18, 0, 0, 0, 0, 0, 0, 244, 63,
            0, 0, 0, 0, 0, 64, 69, 64, 0, 0, 0, 0, 0, 160, 69, 64,
            212, 48, 0, 0, 16, 39, 0, 0, 4, 0, 0, 0, 208, 7, 0, 0,
            16, 39, 0, 0, 176, 4, 0, 0, 200, 50, 0, 0, 160, 15, 0, 0, 112, 23, 0, 0, 212, 48, 0, 0
        ]))
        #expect(compact.count * 2 <= legacy.count)
        let decoded = try #require(WatchPayload.decode(from: compact))
        #expect(decoded == fullWeek)
        var state = WatchPayloadAcceptanceState()
        let accepted = state.accept(decoded)
        #expect(accepted)
        let duplicate = try JSONDecoder().decode(WatchPayload.self, from: legacy)
        let acceptedDuplicate = state.accept(duplicate)
        #expect(!acceptedDuplicate)
    }

    @Test("Compact V1 rejects truncation, surplus bytes, invalid modes, lengths and non-finite values")
    func invalidCompactFrames() throws {
        let valid = try fullWeek.encoded(for: WatchPayload.capabilities, encoder: JSONEncoder())
        for length in 0..<valid.count {
            #expect(WatchPayload.decode(from: valid.prefix(length)) == nil)
        }
        #expect(WatchPayload.decode(from: valid + Data([0])) == nil)
        for (offset, value) in [(1, UInt8(2)), (2, 8), (2, 6)] {
            var corrupt = valid
            corrupt[offset] = value
            #expect(WatchPayload.decode(from: corrupt) == nil)
        }
        for offset in [27, 35, 43] {
            var corrupt = valid
            corrupt.replaceSubrange(offset..<(offset + 8), with: repeatElement(UInt8.max, count: 8))
            #expect(WatchPayload.decode(from: corrupt) == nil)
        }
    }

    @Test("A retired phone installation cannot overwrite its replacement")
    func retiredSenderCannotReturn() {
        let oldSenderID = UUID()
        let newSenderID = UUID()
        let oldDeliveryDate = Date(timeIntervalSince1970: 100)
        let replacementDeliveryDate = Date(timeIntervalSince1970: 200)
        let oldPayload = WatchPayload(
            senderID: oldSenderID,
            revision: 10,
            todaySteps: 1_000,
            goalSteps: 10_000,
            goalProgress: 0.1,
            currentStreak: 1,
            lastUpdated: oldDeliveryDate,
            weeklySteps: [],
            sentAt: oldDeliveryDate
        )
        let replacementPayload = WatchPayload(
            senderID: newSenderID,
            revision: 1,
            todaySteps: 1_100,
            goalSteps: 10_000,
            goalProgress: 0.11,
            currentStreak: 1,
            lastUpdated: replacementDeliveryDate,
            weeklySteps: [],
            sentAt: replacementDeliveryDate
        )

        var state = WatchPayloadAcceptanceState()
        let acceptedOld = state.accept(oldPayload)
        let acceptedReplacement = state.accept(replacementPayload)
        let acceptedRetired = state.accept(oldPayload)
        #expect(acceptedOld)
        #expect(acceptedReplacement)
        #expect(!acceptedRetired)
    }

    @Test("An older queued sender cannot displace the current phone after watch state reset")
    func olderUnknownSenderCannotDisplaceCurrentPhone() {
        let currentPayload = WatchPayload(
            senderID: UUID(),
            revision: 1,
            todaySteps: 2_000,
            goalSteps: 10_000,
            goalProgress: 0.2,
            currentStreak: 2,
            lastUpdated: Date(timeIntervalSince1970: 200),
            weeklySteps: [],
            sentAt: Date(timeIntervalSince1970: 200)
        )
        let olderQueuedPayload = WatchPayload(
            senderID: UUID(),
            revision: 100,
            todaySteps: 1_000,
            goalSteps: 10_000,
            goalProgress: 0.1,
            currentStreak: 1,
            lastUpdated: Date(timeIntervalSince1970: 100),
            weeklySteps: [],
            sentAt: Date(timeIntervalSince1970: 100)
        )

        var state = WatchPayloadAcceptanceState()
        let acceptedCurrent = state.accept(currentPayload)
        let acceptedOlderSender = state.accept(olderQueuedPayload)
        #expect(acceptedCurrent)
        #expect(!acceptedOlderSender)
    }
}

// MARK: - WatchSyncService throttle (2026-05-19 audit)

#if canImport(WatchConnectivity)
@Suite("WatchSyncService throttle")
@MainActor
struct WatchSyncServiceThrottleTests {
    @Test("Goal, streak, week and day changes release the watch throttle", arguments: ["goal", "streak", "week", "day"], [0, 3])
    func metadataChangesReleaseThrottle(field: String, stepDelta: Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let midnight = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_700_006_400))
        let last = midnight.addingTimeInterval(-1)
        let previous = snapshot(steps: 1_000, lastUpdated: last)
        let next = snapshot(
            steps: 1_000 + stepDelta,
            goal: field == "goal" ? 12_000 : 10_000,
            streak: field == "streak" ? 4 : 3,
            week: field == "week" ? [900, 1_000] : [800, 1_000],
            lastUpdated: field == "day" ? midnight : last
        )

        #expect(shouldSendSnapshot(previous: previous, next: next, lastSentAt: last, now: midnight, calendar: calendar))
    }

    @Test("Unchanged snapshots and ordinary subthreshold ticks stay throttled", arguments: [0, 1, 3])
    func ordinarySnapshotUpdatesStayThrottled(stepDelta: Int) {
        let last = Date(timeIntervalSince1970: 100)
        let previous = snapshot(steps: 1_000, lastUpdated: last)
        let next = snapshot(steps: 1_000 + stepDelta, lastUpdated: last.addingTimeInterval(1))

        #expect(!shouldSendSnapshot(previous: previous, next: next, lastSentAt: last, now: last.addingTimeInterval(1)))
    }

    private func snapshot(
        steps: Int,
        goal: Int = 10_000,
        streak: Int = 3,
        week: [Int] = [800, 1_000],
        lastUpdated: Date,
        activityMode: ActivityTrackingMode = .steps
    ) -> SharedStepData {
        SharedStepData(
            todaySteps: steps,
            goalSteps: goal,
            goalProgress: Double(steps) / Double(goal),
            currentStreak: streak,
            lastUpdated: lastUpdated,
            weeklySteps: week,
            activityMode: activityMode
        )
    }

    private func shouldSendSnapshot(
        previous: SharedStepData,
        next: SharedStepData,
        lastSentAt: Date,
        now: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> Bool {
        WatchSyncService.shouldSendReachableMessage(
            lastSentAt: lastSentAt,
            lastSentData: previous,
            newData: next,
            now: now,
            calendar: calendar
        )
    }

    @Test("Watch send throttle releases immediately when the activity mode changes")
    func watchThrottleReleasesOnActivityModeChange() {
        let now = Date(timeIntervalSince1970: 2_000)
        let shouldSend = WatchSyncService.shouldSendReachableMessage(
            lastSentAt: now.addingTimeInterval(-1),
            lastSentData: snapshot(steps: 500, lastUpdated: now),
            newData: snapshot(steps: 500, lastUpdated: now, activityMode: .wheelchairPushes),
            now: now
        )
        #expect(shouldSend)
    }

    @Test("First reachable message is always sent")
    func firstReachableMessageIsAlwaysSent() {
        let shouldSend = WatchSyncService.shouldSendReachableMessage(
            lastSentAt: nil,
            lastSentData: nil,
            newData: snapshot(steps: 100, lastUpdated: Date(timeIntervalSince1970: 0)),
            now: Date(timeIntervalSince1970: 0)
        )
        #expect(shouldSend == true)
    }

    @Test("Big step deltas inside the window still bust the throttle")
    func bigDeltasBustTheThrottle() {
        let last = Date(timeIntervalSince1970: 100)
        let now = last.addingTimeInterval(1)
        let shouldSend = WatchSyncService.shouldSendReachableMessage(
            lastSentAt: last,
            lastSentData: snapshot(steps: 1000, lastUpdated: last),
            newData: snapshot(steps: 1020, lastUpdated: now),
            now: now
        )
        #expect(shouldSend == true)
    }

    @Test("A changed count is due after 5 seconds; an unchanged one waits 45 minutes", arguments: [
        (1001, 6.0, true), (1000, 6.0, false), (1000, 45.0 * 60 - 1, false), (1000, 45.0 * 60, true)
    ])
    func releasesByStaleness(steps: Int, elapsed: Double, isDue: Bool) {
        let last = Date(timeIntervalSince1970: 1_800_003_600)
        let now = last.addingTimeInterval(elapsed)
        let shouldSend = WatchSyncService.shouldSendReachableMessage(
            lastSentAt: last,
            lastSentData: snapshot(steps: 1000, lastUpdated: last),
            newData: snapshot(steps: steps, lastUpdated: now),
            now: now
        )
        #expect(shouldSend == isDue)
    }

    @Test("Durable userInfo transfer is skipped when context or reachable message succeeded")
    func durableUserInfoFallbackDeduplication() {
        #expect(!WatchSyncService.shouldSendDurableUserInfoTransfer(
            shouldQueueTransfer: true,
            contextUpdateSucceeded: true,
            sentReachableMessage: true
        ))
        #expect(!WatchSyncService.shouldSendDurableUserInfoTransfer(
            shouldQueueTransfer: true,
            contextUpdateSucceeded: true,
            sentReachableMessage: false
        ))
        #expect(!WatchSyncService.shouldSendDurableUserInfoTransfer(
            shouldQueueTransfer: true,
            contextUpdateSucceeded: false,
            sentReachableMessage: true
        ))
        #expect(WatchSyncService.shouldSendDurableUserInfoTransfer(
            shouldQueueTransfer: true,
            contextUpdateSucceeded: false,
            sentReachableMessage: false
        ))
    }

    @Test("Durable transfer queue throttles within 10 minutes and bypasses on mode change")
    func durableTransferQueueThrottlePolicy() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        #expect(WatchSyncService.shouldQueueDurableTransfer(
            lastQueuedAt: nil,
            lastQueuedMode: nil,
            activityMode: .steps,
            now: t0
        ))
        #expect(!WatchSyncService.shouldQueueDurableTransfer(
            lastQueuedAt: t0,
            lastQueuedMode: .steps,
            activityMode: .steps,
            now: t0.addingTimeInterval(6)
        ))
        #expect(!WatchSyncService.shouldQueueDurableTransfer(
            lastQueuedAt: t0,
            lastQueuedMode: .steps,
            activityMode: .steps,
            now: t0.addingTimeInterval(599)
        ))
        #expect(WatchSyncService.shouldQueueDurableTransfer(
            lastQueuedAt: t0,
            lastQueuedMode: .steps,
            activityMode: .steps,
            now: t0.addingTimeInterval(600)
        ))
        #expect(WatchSyncService.shouldQueueDurableTransfer(
            lastQueuedAt: t0,
            lastQueuedMode: .steps,
            activityMode: .wheelchairPushes,
            now: t0.addingTimeInterval(6)
        ))
    }

    @Test("Stale reachable sendMessage error does not clear newer send throttle")
    func staleSendMessageFailureGenerationIgnored() {
        #expect(WatchSyncService.shouldHandleSendMessageFailure(
            failedGeneration: 2,
            latestGeneration: 2
        ))
        #expect(!WatchSyncService.shouldHandleSendMessageFailure(
            failedGeneration: 1,
            latestGeneration: 2
        ))
    }

    @Test("sendMessage error handler runs off main actor and notifies fallback callback")
    func sendMessageErrorHandlerInvokesFallbackOffMainActor() async {
        actor Flag {
            var called = false
            func mark() { called = true }
        }
        let flag = Flag()
        let handler = WatchSyncService.makeSendMessageErrorHandler {
            Task { await flag.mark() }
        }

        await Task.detached {
            handler(NSError(domain: "WCErrorDomain", code: 7007))
        }.value

        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while !(await flag.called), ContinuousClock.now < deadline {
            await Task.yield()
        }
        #expect(await flag.called)
    }
}
#endif

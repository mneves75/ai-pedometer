import Foundation

struct WatchPayload: Codable, Equatable, Sendable {
    let senderID: UUID?
    let revision: UInt64?
    let todaySteps: Int
    let goalSteps: Int
    let goalProgress: Double
    let currentStreak: Int
    let lastUpdated: Date
    let weeklySteps: [Int]
    let sentAt: Date?
    /// What `todaySteps` counts. Payloads from a phone that predates this field decode as `.steps`.
    let activityMode: ActivityTrackingMode

    init(
        senderID: UUID? = nil,
        revision: UInt64? = nil,
        todaySteps: Int,
        goalSteps: Int,
        goalProgress: Double,
        currentStreak: Int,
        lastUpdated: Date,
        weeklySteps: [Int],
        sentAt: Date? = nil,
        activityMode: ActivityTrackingMode = .steps
    ) {
        self.senderID = senderID
        self.revision = revision
        self.todaySteps = todaySteps
        self.goalSteps = goalSteps
        self.goalProgress = goalProgress
        self.currentStreak = currentStreak
        self.lastUpdated = lastUpdated
        self.weeklySteps = weeklySteps
        self.sentAt = sentAt
        self.activityMode = activityMode
    }

    private enum CodingKeys: String, CodingKey {
        case senderID
        case revision
        case todaySteps
        case goalSteps
        case goalProgress
        case currentStreak
        case lastUpdated
        case weeklySteps
        case sentAt
        case activityMode
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        senderID = try container.decodeIfPresent(UUID.self, forKey: .senderID)
        revision = try container.decodeIfPresent(UInt64.self, forKey: .revision)
        todaySteps = SharedStepData.clampDecodedCount(try container.decode(Int.self, forKey: .todaySteps))
        goalSteps = SharedStepData.clampDecodedCount(try container.decode(Int.self, forKey: .goalSteps))
        goalProgress = SharedStepData.clampDecodedProgress(try container.decode(Double.self, forKey: .goalProgress))
        currentStreak = SharedStepData.clampDecodedCount(try container.decode(Int.self, forKey: .currentStreak))
        lastUpdated = try container.decode(Date.self, forKey: .lastUpdated)
        let decodedWeekly = try container.decode([Int].self, forKey: .weeklySteps)
        weeklySteps = decodedWeekly.prefix(SharedStepData.maxWeeklyEntries).map(SharedStepData.clampDecodedCount)
        sentAt = try container.decodeIfPresent(Date.self, forKey: .sentAt)
        // `try?`: a mode this build does not know (written by a newer phone) must not discard the whole snapshot.
        activityMode = (try? container.decodeIfPresent(ActivityTrackingMode.self, forKey: .activityMode)) ?? .steps
    }

    var deliveryOrder: Date {
        sentAt ?? lastUpdated
    }

    func normalizedForRendering(at renderDate: Date, calendar: Calendar = .autoupdatingCurrent) -> WatchPayload {
        let rendered = SharedStepData(
            todaySteps: todaySteps, goalSteps: goalSteps, goalProgress: goalProgress,
            currentStreak: currentStreak, lastUpdated: lastUpdated,
            weeklySteps: weeklySteps, activityMode: activityMode
        ).normalizedForRendering(at: renderDate, calendar: calendar)
        return WatchPayload(
            senderID: senderID, revision: revision,
            todaySteps: rendered.todaySteps, goalSteps: rendered.goalSteps,
            goalProgress: rendered.goalProgress, currentStreak: rendered.currentStreak,
            lastUpdated: lastUpdated, weeklySteps: rendered.weeklySteps, sentAt: sentAt,
            activityMode: activityMode
        )
    }

    static func shouldAccept(_ candidate: WatchPayload, after latestAcceptedOrder: Date?) -> Bool {
        guard let latestAcceptedOrder else { return true }
        return candidate.deliveryOrder > latestAcceptedOrder
    }

    static let transferKey = "payload"

    static let placeholder = WatchPayload(
        todaySteps: 0,
        goalSteps: 10_000,
        goalProgress: 0,
        currentStreak: 0,
        lastUpdated: .now,
        weeklySteps: [],
        sentAt: nil
    )

    static let maxEncodedPayloadBytes = 64 * 1024

    static func decode(from data: Data?) -> WatchPayload? {
        guard let data, data.count <= maxEncodedPayloadBytes else { return nil }
        if data.first == compactVersion { return decodeCompact(data) }
        do {
            return try JSONDecoder().decode(WatchPayload.self, from: data)
        } catch {
            Loggers.sync.error("watch_payload_decode_failed", metadata: [
                "error": error.localizedDescription
            ])
            return nil
        }
    }
}

extension WatchPayload {
    private static let compactVersion: UInt8 = 1
    static let capabilities = ["snapshot": "v1"]

    static func supportsCompact(_ context: [String: Any]) -> Bool {
        context["snapshot"] as? String == "v1"
    }

    // V1 is 63 bytes plus four per day. Integers and Double bit patterns are little-endian.
    // Only a Watch advertising this version can read it. Keep the original JSON for other peers.
    private static let fixedSize = 63

    func encoded(for context: [String: Any], encoder: JSONEncoder) throws -> Data {
        guard Self.supportsCompact(context), let senderID, let revision, let sentAt,
              goalProgress.isFinite, lastUpdated.timeIntervalSinceReferenceDate.isFinite,
              sentAt.timeIntervalSinceReferenceDate.isFinite,
              weeklySteps.count <= SharedStepData.maxWeeklyEntries,
              let today = UInt32(exactly: todaySteps), let goal = UInt32(exactly: goalSteps),
              let streak = UInt32(exactly: currentStreak),
              weeklySteps.allSatisfy({ UInt32(exactly: $0) != nil }) else {
            return try encoder.encode(self)
        }

        var data = Data(capacity: Self.fixedSize + 4 * weeklySteps.count)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(Self.compactVersion)
        data.append(activityMode == .steps ? 0 : 1)
        data.append(UInt8(weeklySteps.count))
        withUnsafeBytes(of: senderID.uuid) { data.append(contentsOf: $0) }
        append(revision)
        append(goalProgress.bitPattern)
        append(lastUpdated.timeIntervalSinceReferenceDate.bitPattern)
        append(sentAt.timeIntervalSinceReferenceDate.bitPattern)
        append(today)
        append(goal)
        append(streak)
        for day in weeklySteps { append(UInt32(day)) }
        return data
    }

    private static func decodeCompact(_ data: Data) -> WatchPayload? {
        data.withUnsafeBytes { bytes in
            guard bytes.count >= fixedSize, bytes[1] <= 1 else { return nil }
            let days = Int(bytes[2])
            guard days <= SharedStepData.maxWeeklyEntries, bytes.count == fixedSize + 4 * days else { return nil }

            func word(_ offset: Int) -> UInt64 {
                UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
            }
            func count(_ offset: Int) -> Int {
                let value = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                return SharedStepData.clampDecodedCount(Int(clamping: value))
            }
            let progress = Double(bitPattern: word(27))
            let updated = Double(bitPattern: word(35))
            let sent = Double(bitPattern: word(43))
            guard progress.isFinite, updated.isFinite, sent.isFinite else { return nil }
            return WatchPayload(
                senderID: UUID(uuid: bytes.loadUnaligned(fromByteOffset: 3, as: uuid_t.self)),
                revision: word(19),
                todaySteps: count(51), goalSteps: count(55),
                goalProgress: SharedStepData.clampDecodedProgress(progress), currentStreak: count(59),
                lastUpdated: Date(timeIntervalSinceReferenceDate: updated),
                weeklySteps: (0..<days).map { count(fixedSize + 4 * $0) },
                sentAt: Date(timeIntervalSinceReferenceDate: sent),
                activityMode: bytes[1] == 0 ? .steps : .wheelchairPushes
            )
        }
    }
}

struct WatchPayloadAcceptanceState: Sendable {
    private(set) var senderID: UUID?
    private(set) var latestRevision: UInt64?
    private(set) var latestLegacyOrder: Date?
    private(set) var latestGlobalOrder: Date?
    private var retiredSenderIDs: Set<UUID> = []

    mutating func accept(_ candidate: WatchPayload) -> Bool {
        if let candidateSenderID = candidate.senderID,
           let candidateRevision = candidate.revision {
            if candidateSenderID == senderID {
                guard candidateRevision > (latestRevision ?? 0) else { return false }
            } else {
                guard !retiredSenderIDs.contains(candidateSenderID) else { return false }
                if let senderID {
                    guard candidate.deliveryOrder > (latestGlobalOrder ?? .distantPast) else {
                        return false
                    }
                    retiredSenderIDs.insert(senderID)
                }
                senderID = candidateSenderID
            }

            latestRevision = candidateRevision
            latestLegacyOrder = nil
            latestGlobalOrder = max(latestGlobalOrder ?? .distantPast, candidate.deliveryOrder)
            return true
        }

        guard senderID == nil else { return false }
        guard WatchPayload.shouldAccept(candidate, after: latestLegacyOrder) else { return false }
        latestLegacyOrder = candidate.deliveryOrder
        latestGlobalOrder = candidate.deliveryOrder
        return true
    }
}

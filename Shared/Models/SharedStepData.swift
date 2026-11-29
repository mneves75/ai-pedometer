import Foundation

struct SharedStepData: Codable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let todaySteps: Int
    let goalSteps: Int
    let goalProgress: Double
    let currentStreak: Int
    let lastUpdated: Date
    let weeklySteps: [Int]
    /// What `todaySteps` counts. Payloads written before this field existed decode as `.steps`.
    let activityMode: ActivityTrackingMode

    init(
        todaySteps: Int,
        goalSteps: Int,
        goalProgress: Double,
        currentStreak: Int,
        lastUpdated: Date,
        weeklySteps: [Int],
        activityMode: ActivityTrackingMode = .steps,
        schemaVersion: Int = SharedStepData.currentSchemaVersion
    ) {
        self.schemaVersion = schemaVersion
        self.todaySteps = todaySteps
        self.goalSteps = goalSteps
        self.goalProgress = goalProgress
        self.currentStreak = currentStreak
        self.lastUpdated = lastUpdated
        self.weeklySteps = weeklySteps
        self.activityMode = activityMode
    }

    private enum CompactCodingKeys: String, CodingKey {
        case schemaVersion = "v"
        case todaySteps = "t"
        case goalSteps = "g"
        case goalProgress = "p"
        case currentStreak = "k"
        case lastUpdated = "u"
        case weeklySteps = "w"
        case activityMode
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case todaySteps
        case goalSteps
        case goalProgress
        case currentStreak
        case lastUpdated
        case weeklySteps
        case activityMode
    }

    private static let maxDecodedCount = Int.max / 1_000

    private static func clampDecodedCount(_ value: Int) -> Int {
        min(max(value, 0), maxDecodedCount)
    }

    private static func clampDecodedProgress(_ value: Double) -> Double {
        value.isFinite && value >= 0 ? value : 0
    }

    init(from decoder: any Decoder) throws {
        let compact = try decoder.container(keyedBy: CompactCodingKeys.self)
        if compact.contains(.todaySteps) {
            schemaVersion = try compact.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
            todaySteps = Self.clampDecodedCount(try compact.decode(Int.self, forKey: .todaySteps))
            goalSteps = Self.clampDecodedCount(try compact.decode(Int.self, forKey: .goalSteps))
            goalProgress = Self.clampDecodedProgress(try compact.decode(Double.self, forKey: .goalProgress))
            currentStreak = Self.clampDecodedCount(try compact.decode(Int.self, forKey: .currentStreak))
            lastUpdated = try compact.decode(Date.self, forKey: .lastUpdated)
            weeklySteps = try compact.decode([Int].self, forKey: .weeklySteps).map(Self.clampDecodedCount)
            // `try?`: a mode this build does not know (written by a newer phone) must not discard the whole snapshot.
            activityMode = (try? compact.decodeIfPresent(ActivityTrackingMode.self, forKey: .activityMode)) ?? .steps
            return
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        todaySteps = Self.clampDecodedCount(try container.decode(Int.self, forKey: .todaySteps))
        goalSteps = Self.clampDecodedCount(try container.decode(Int.self, forKey: .goalSteps))
        goalProgress = Self.clampDecodedProgress(try container.decode(Double.self, forKey: .goalProgress))
        currentStreak = Self.clampDecodedCount(try container.decode(Int.self, forKey: .currentStreak))
        lastUpdated = try container.decode(Date.self, forKey: .lastUpdated)
        weeklySteps = try container.decode([Int].self, forKey: .weeklySteps).map(Self.clampDecodedCount)
        // `try?`: a mode this build does not know (written by a newer phone) must not discard the whole snapshot.
        activityMode = (try? container.decodeIfPresent(ActivityTrackingMode.self, forKey: .activityMode)) ?? .steps
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CompactCodingKeys.self)
        if schemaVersion != Self.currentSchemaVersion {
            try container.encode(schemaVersion, forKey: .schemaVersion)
        }
        try container.encode(todaySteps, forKey: .todaySteps)
        try container.encode(goalSteps, forKey: .goalSteps)
        try container.encode(goalProgress, forKey: .goalProgress)
        try container.encode(currentStreak, forKey: .currentStreak)
        try container.encode(lastUpdated, forKey: .lastUpdated)
        try container.encode(weeklySteps, forKey: .weeklySteps)
        if activityMode != .steps {
            try container.encode(activityMode, forKey: .activityMode)
        }
    }

    var isStale: Bool {
        isStale(referenceDate: .now)
    }

    func isStale(referenceDate: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        guard calendar.isDate(lastUpdated, inSameDayAs: referenceDate) else { return true }
        let age = referenceDate.timeIntervalSince(lastUpdated)
        return !(0...3600).contains(age)
    }

    /// Returns the payload as it should be presented at `renderDate`.
    ///
    /// Widget timeline entries are rendered long after they are built, and the app may not have written
    /// since. When this payload belongs to an earlier day its day-scoped values are not today's, so
    /// presenting them would credit the user for steps they have not taken and show a completed goal ring.
    /// Those fields are reset while the goal is kept, so the ring still has a target.
    ///
    /// Deliberately narrower than `isStale`, which is also true for same-day data more than an hour old:
    /// that is still today's best-known progress and must be shown as-is.
    func normalizedForRendering(at renderDate: Date, calendar: Calendar = .autoupdatingCurrent) -> SharedStepData {
        guard !calendar.isDate(lastUpdated, inSameDayAs: renderDate) else { return self }

        let startOfLastUpdated = calendar.startOfDay(for: lastUpdated)
        let startOfRender = calendar.startOfDay(for: renderDate)
        let daysElapsed = calendar.dateComponents([.day], from: startOfLastUpdated, to: startOfRender).day ?? 0

        let shiftedWeeklySteps: [Int]
        if weeklySteps.isEmpty {
            shiftedWeeklySteps = []
        } else if daysElapsed <= 0 || daysElapsed >= weeklySteps.count {
            shiftedWeeklySteps = Array(repeating: 0, count: weeklySteps.count)
        } else {
            shiftedWeeklySteps = Array(weeklySteps.dropFirst(daysElapsed)) + Array(repeating: 0, count: daysElapsed)
        }

        let preservesStreak = daysElapsed == 1
            && goalSteps > 0 && todaySteps >= goalSteps

        return SharedStepData(
            todaySteps: 0,
            goalSteps: goalSteps,
            goalProgress: 0,
            currentStreak: preservesStreak ? currentStreak : 0,
            lastUpdated: lastUpdated,
            weeklySteps: shiftedWeeklySteps,
            activityMode: activityMode,
            schemaVersion: schemaVersion
        )
    }

    /// The data a widget snapshot should present.
    ///
    /// Stored data is normalized to `renderDate` like every timeline entry, so a snapshot cannot show
    /// yesterday's total as today's. Sample data is only for the widget gallery (`isPreview`) when nothing has
    /// been stored yet; anywhere else it would present fabricated steps and a streak as the user's own, so
    /// the caller gets nil and renders its redacted placeholder.
    static func widgetSnapshotData(
        stored: SharedStepData?,
        isPreview: Bool,
        at renderDate: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> SharedStepData? {
        if let stored {
            return stored.normalizedForRendering(at: renderDate, calendar: calendar)
        }
        return isPreview ? widgetGallerySample(lastUpdated: renderDate) : nil
    }

    /// Illustrative values for the widget gallery and WidgetKit's placeholder. Never the user's data.
    static func widgetGallerySample(lastUpdated: Date = .now) -> SharedStepData {
        SharedStepData(
            todaySteps: 6420,
            goalSteps: AppConstants.defaultDailyGoal,
            goalProgress: 0.642,
            currentStreak: 12,
            lastUpdated: lastUpdated,
            weeklySteps: [5400, 6100, 7200, 8300, 9100, 10200, 6420]
        )
    }
}

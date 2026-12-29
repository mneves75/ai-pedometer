import Foundation
import SwiftData

/// One week of a plan, stored as JSON in `TrainingPlanRecord.weeklyTargetsJSON`.
struct WeeklyTarget: Codable, Equatable, Sendable {
    let weekNumber: Int
    /// Steps or wheelchair pushes a day.
    let dailyStepTarget: Int
    let activeDaysRequired: Int
    let focusTip: String
}

@Model
final class TrainingPlanRecord {
    var id: UUID = UUID()
    var name: String = ""
    var planDescription: String = ""
    var startDate: Date = Date.now
    var endDate: Date?
    var weeklyTargetsJSON: Data = Data()
    var status: String = PlanStatus.active.rawValue
    var primaryGoal: String = ""
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now
    var deletedAt: Date?
    @Transient private var cachedWeeklyTargetsData: Data?
    @Transient private var cachedWeeklyTargetsValue: [WeeklyTarget]?

    private static let weeklyTargetsEncoder = JSONEncoder()
    private static let weeklyTargetsDecoder = JSONDecoder()
    
    enum PlanStatus: String, Codable, Sendable {
        case active
        case completed
        case paused
        case abandoned
    }
    
    init() {}
    
    var planStatus: PlanStatus {
        get {
            guard let resolved = PlanStatus(rawValue: status) else {
                Loggers.ai.error("ai.training_plan_invalid_status", metadata: ["status": status])
                return .abandoned
            }
            return resolved
        }
        set { status = newValue.rawValue }
    }
    
    var weeklyTargets: [WeeklyTarget] {
        get {
            decodedWeeklyTargets() ?? []
        }
        set {
            do {
                let encoded = try Self.weeklyTargetsEncoder.encode(newValue)
                weeklyTargetsJSON = encoded
                cachedWeeklyTargetsData = encoded
                cachedWeeklyTargetsValue = newValue
            } catch {
                Loggers.ai.error("ai.training_plan_weekly_targets_encode_failed", metadata: [
                    "error": error.localizedDescription
                ])
            }
        }
    }
    
    var isActive: Bool {
        planStatus == .active && hasValidPlanData && deletedAt == nil
    }
    
    var progressPercentage: Double {
        guard let endDate = endDate ?? Calendar.current.date(byAdding: .weekOfYear, value: weeklyTargets.count, to: startDate) else {
            return 0
        }
        
        let totalDuration = endDate.timeIntervalSince(startDate)
        let elapsed = Date.now.timeIntervalSince(startDate)
        
        guard totalDuration > 0 else { return 0 }
        return min(max(elapsed / totalDuration, 0), 1)
    }
    
    var currentWeek: Int {
        currentWeek(on: .now)
    }

    func currentWeek(on date: Date, calendar: Calendar = .current) -> Int {
        currentWeek(on: date, calendar: calendar, weekCount: weeklyTargets.count)
    }

    private func currentWeek(on date: Date, calendar: Calendar, weekCount: Int) -> Int {
        guard weekCount > 0 else { return 0 }
        let startDay = calendar.startOfDay(for: startDate)
        let currentDay = calendar.startOfDay(for: date)
        let daysElapsed = max(calendar.dateComponents([.day], from: startDay, to: currentDay).day ?? 0, 0)
        let weekIndex = daysElapsed / 7
        let week = weekIndex + 1
        return min(max(week, 1), weekCount)
    }
    
    var currentWeekTarget: WeeklyTarget? {
        let targets = weeklyTargets
        let index = currentWeek(on: .now, calendar: .current, weekCount: targets.count) - 1
        guard index >= 0, index < targets.count else { return nil }
        return targets[index]
    }

    var hasValidPlanData: Bool {
        guard PlanStatus(rawValue: status) != nil else { return false }
        guard let targets = decodedWeeklyTargets() else { return false }
        return !targets.isEmpty
    }

    private func decodedWeeklyTargets() -> [WeeklyTarget]? {
        let data = weeklyTargetsJSON
        guard !data.isEmpty else { return [] }
        if cachedWeeklyTargetsData == data, let cachedWeeklyTargetsValue {
            return cachedWeeklyTargetsValue
        }
        do {
            let decoded = try Self.weeklyTargetsDecoder.decode([WeeklyTarget].self, from: data)
            cachedWeeklyTargetsData = data
            cachedWeeklyTargetsValue = decoded
            return decoded
        } catch {
            Loggers.ai.error("ai.training_plan_weekly_targets_decode_failed", metadata: [
                "error": error.localizedDescription
            ])
            return nil
        }
    }
}

extension TrainingPlanRecord.PlanStatus {
    var localizedName: String {
        switch self {
        case .active:
            return L10n.localized("Active", comment: "Training plan status label")
        case .completed:
            return L10n.localized("Completed", comment: "Training plan status label")
        case .paused:
            return L10n.localized("Paused", comment: "Training plan status label")
        case .abandoned:
            return L10n.localized("Abandoned", comment: "Training plan status label")
        }
    }
}

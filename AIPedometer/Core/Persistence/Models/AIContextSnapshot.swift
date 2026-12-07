import Foundation
import SwiftData

/// Caches aggregated user data for fast AI context injection.
/// Updated on sync; AI services read from this instead of querying HealthKit directly.
@Model
final class AIContextSnapshot {
    // MARK: - Last 7 Days
    
    /// Daily step totals for the past 7 days (index 0 = oldest, 6 = today)
    var last7DaysSteps: [Int]
    
    /// Average steps per day over the last 7 days
    var last7DaysAverage: Int
    
    /// Number of days goal was hit in the last 7 days
    var last7DaysGoalHitCount: Int
    
    // MARK: - Last 4 Weeks
    
    /// Weekly averages for the past 4 weeks (index 0 = oldest, 3 = current)
    var last4WeeksAverages: [Int]
    
    /// Trend direction: "increasing", "decreasing", or "stable"
    var weekOverWeekTrend: String
    
    // MARK: - Streaks
    
    var currentStreak: Int
    var longestStreak: Int
    
    // MARK: - Recent Activity
    
    var recentWorkoutCount: Int
    var lastWorkoutDate: Date?
    var totalBadgesEarned: Int
    
    // MARK: - Goals
    
    var currentDailyGoal: Int
    
    // MARK: - Metadata
    
    var snapshotDate: Date
    var lastUpdated: Date
    var deletedAt: Date?
    
    init(
        last7DaysSteps: [Int] = [],
        last7DaysAverage: Int = 0,
        last7DaysGoalHitCount: Int = 0,
        last4WeeksAverages: [Int] = [],
        weekOverWeekTrend: String = "stable",
        currentStreak: Int = 0,
        longestStreak: Int = 0,
        recentWorkoutCount: Int = 0,
        lastWorkoutDate: Date? = nil,
        totalBadgesEarned: Int = 0,
        currentDailyGoal: Int = 10000
    ) {
        self.last7DaysSteps = last7DaysSteps
        self.last7DaysAverage = last7DaysAverage
        self.last7DaysGoalHitCount = last7DaysGoalHitCount
        self.last4WeeksAverages = last4WeeksAverages
        self.weekOverWeekTrend = weekOverWeekTrend
        self.currentStreak = currentStreak
        self.longestStreak = longestStreak
        self.recentWorkoutCount = recentWorkoutCount
        self.lastWorkoutDate = lastWorkoutDate
        self.totalBadgesEarned = totalBadgesEarned
        self.currentDailyGoal = currentDailyGoal
        self.snapshotDate = Date.now
        self.lastUpdated = Date.now
    }
}

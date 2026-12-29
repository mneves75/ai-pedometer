import Foundation
import os

struct DailyStepSummary: Sendable, Equatable, Identifiable {
    var id: Date { date }

    let date: Date
    let steps: Int
    let distance: Double
    let floors: Int
    let calories: Double
    let goal: Int

    var goalMet: Bool {
        steps >= goal
    }

    var progress: Double {
        guard goal > 0 else { return 0 }
        return Double(steps) / Double(goal)
    }

    var dateString: String {
        Self.formattedLabels(for: date).dateString
    }

    var dayName: String {
        Self.formattedLabels(for: date).dayName
    }

    private struct DateCacheKey: Hashable, Sendable {
        let seconds: Int64
        let localeID: String
        let timeZoneID: String
        let calendarID: String
    }

    struct FormattedLabels: Sendable {
        let dateString: String
        let dayName: String
    }

    private static let abbreviatedDateFormatter = Date.FormatStyle(date: .abbreviated, time: .omitted)
    private static let weekdayAbbreviatedFormatter = Date.FormatStyle.dateTime.weekday(.abbreviated)
    private static let labelCache = OSAllocatedUnfairLock<[DateCacheKey: FormattedLabels]>(initialState: [:])
    private static let maxLabelCacheEntries = 64

    static func formattedLabels(
        for date: Date,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> FormattedLabels {
        let referenceSeconds = date.timeIntervalSinceReferenceDate
        func compute() -> FormattedLabels {
            var dateStyle = abbreviatedDateFormatter
            var weekdayStyle = weekdayAbbreviatedFormatter
            dateStyle.timeZone = timeZone
            weekdayStyle.timeZone = timeZone
            return FormattedLabels(
                dateString: dateStyle.format(date),
                dayName: weekdayStyle.format(date)
            )
        }
        guard referenceSeconds.isFinite, abs(referenceSeconds) < 1e15 else {
            return compute()
        }
        let key = DateCacheKey(
            seconds: Int64(referenceSeconds.rounded(.down)),
            localeID: Locale.autoupdatingCurrent.identifier,
            timeZoneID: timeZone.identifier,
            calendarID: String(describing: Calendar.autoupdatingCurrent.identifier)
        )
        if let cached = labelCache.withLock({ $0[key] }) {
            return cached
        }
        let labels = compute()
        labelCache.withLock { cache in
            if cache.count >= maxLabelCacheEntries {
                cache.removeAll(keepingCapacity: true)
            }
            cache[key] = labels
        }
        return labels
    }
}

extension Array where Element == DailyStepSummary {
    var maxStepsValue: Int {
        Swift.max(map(\.steps).max() ?? 0, 1)
    }

    var sortedByDateDescending: [DailyStepSummary] {
        sorted { $0.date > $1.date }
    }
}

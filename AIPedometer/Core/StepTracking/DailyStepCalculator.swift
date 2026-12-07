import Foundation

struct DailyStepCalculator {
    private let calendar: Calendar

    init(calendar: Calendar = .autoupdatingCurrent) {
        self.calendar = calendar
    }

    func startOfDay(for date: Date) -> Date {
        calendar.startOfDay(for: date)
    }

    func endOfDay(for date: Date) -> Date {
        guard let nextDay = calendar.date(byAdding: .day, value: 1, to: startOfDay(for: date)) else {
            return date
        }
        return calendar.startOfDay(for: nextDay)
    }

    func dailyRanges(days: Int, endingOn endDate: Date = .now) -> [(start: Date, end: Date)] {
        var ranges: [(Date, Date)] = []
        for offset in 0..<days {
            guard let date = calendar.date(byAdding: .day, value: -offset, to: endDate) else { continue }
            let start = startOfDay(for: date)
            let end = endOfDay(for: date)
            ranges.append((start, end))
        }
        return ranges.reversed()
    }

    func didCrossMidnight(previousDate: Date, currentDate: Date) -> Bool {
        !calendar.isDate(previousDate, inSameDayAs: currentDate)
    }

    func calendarDaysBetween(from previousDate: Date, to currentDate: Date) -> Int {
        let previousStart = startOfDay(for: previousDate)
        let currentStart = startOfDay(for: currentDate)
        return calendar.dateComponents([.day], from: previousStart, to: currentStart).day ?? 0
    }

    func addingDays(_ days: Int, to date: Date) -> Date? {
        calendar.date(byAdding: .day, value: days, to: startOfDay(for: date))
    }
}

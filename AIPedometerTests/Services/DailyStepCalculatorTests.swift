import Foundation
import Testing

@testable import AIPedometer

struct DailyStepCalculatorTests {
    @Test("Midnight spring-forward DST keeps contiguous day boundaries without a 1-hour gap")
    func midnightDSTKeepsContiguousBoundaries() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Santiago"))
        let calculator = DailyStepCalculator(calendar: calendar)

        // America/Santiago springs forward at 00:00 -> 01:00 on 2026-09-06.
        let sept5Noon = try #require(calendar.date(from: DateComponents(year: 2026, month: 9, day: 5, hour: 12)))
        let sept6Noon = try #require(calendar.date(from: DateComponents(year: 2026, month: 9, day: 6, hour: 12)))

        let sept5End = calculator.endOfDay(for: sept5Noon)
        let sept6Start = calculator.startOfDay(for: sept6Noon)
        #expect(sept5End == sept6Start)
    }
}

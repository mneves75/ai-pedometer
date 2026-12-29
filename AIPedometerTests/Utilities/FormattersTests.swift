import Foundation
import Testing

@testable import AIPedometer

@MainActor
struct FormattersTests {
    @Test
    func stepCountFormatterUsesDecimalStyle() {
        let result = Formatters.stepCountString(10_000)
        #expect(result.contains(",") || result.contains("."))
    }

    @Test
    func caloriesFormatterHasNoFractionDigits() {
        let result = Formatters.caloriesString(320.75)
        #expect(result == "321" || result == "320")
    }

    // Exact strings assume the simulator's region is not the injected one: a legacy formatter applies the
    // device's Number Format override to a locale whose identifier matches the current locale.
    @Test(arguments: [
        (meters: 0.0, expected: "0 m"),
        (meters: 500.0, expected: "500 m"),
        (meters: 999.4, expected: "999 m"),
        (meters: 999.5, expected: "1 km"),
        (meters: 999.6, expected: "1 km"),
        (meters: 1_234.0, expected: "1,23 km"),
        (meters: 42_195.0, expected: "42,2 km"),
    ])
    func metricDistanceSwitchesToKilometersAfterRounding(meters: Double, expected: String) {
        #expect(normalized(Formatters.distanceString(meters: meters, locale: Locale(identifier: "de_DE"))) == expected)
    }

    @Test
    func imperialRegionsUseMilesFeetAndInches() {
        let britain = Locale(identifier: "en_GB")
        #expect(normalized(Formatters.distanceString(meters: 5_000, locale: britain)) == "3.11 mi")
        #expect(normalized(Formatters.elevationString(meters: 30, locale: britain)) == "98 ft")
        #expect(normalized(Formatters.stepLengthString(meters: 0.75, locale: britain)) == "29.5 in")

        let unitedStates = Locale(identifier: "en_US")
        #expect(normalized(Formatters.distanceString(meters: 5_000, locale: unitedStates)).hasSuffix(" mi"))
        #expect(normalized(Formatters.elevationString(meters: 30, locale: unitedStates)).hasSuffix(" ft"))
        #expect(normalized(Formatters.stepLengthString(meters: 0.75, locale: unitedStates)).hasSuffix(" in"))
    }

    @Test
    func metricMeasurementSystemWinsOverAUnitedStatesRegion() {
        let locale = Locale(identifier: "en_US@measure=metric")
        #expect(normalized(Formatters.distanceString(meters: 5_000, locale: locale)) == "5 km")
        #expect(normalized(Formatters.elevationString(meters: 30, locale: locale)) == "30 m")
        #expect(normalized(Formatters.stepLengthString(meters: 0.75, locale: locale)) == "75 cm")
    }

    @Test
    func repeatedLengthsFollowLocaleAndUsageAfterSwitchingBack() {
        let metric = Locale(identifier: "en_US@measure=metric")
        let imperial = Locale(identifier: "en_GB")
        for locale in [metric, imperial, metric] {
            for _ in 0..<2 {
                let labels = [
                    Formatters.distanceString(meters: 5_000, locale: locale),
                    Formatters.elevationString(meters: 30, locale: locale),
                    Formatters.stepLengthString(meters: 0.75, locale: locale),
                ].map(normalized)
                let expected = locale == metric ? ["5 km", "30 m", "75 cm"] : ["3.11 mi", "98 ft", "29.5 in"]
                #expect(labels == expected)
            }
        }
    }

    @Test
    func unitFollowsTheUsageNotOneSystemWideChoice() {
        let canada = Locale(identifier: "en_CA")
        #expect(Formatters.distanceString(meters: 5_000, locale: canada).hasSuffix("km"))
        #expect(normalized(Formatters.stepLengthString(meters: 0.75, locale: canada)).hasSuffix(" in"))
    }

    @Test
    func brazilianPortugueseLengthsKeepTheirForm() {
        let brazil = Locale(identifier: "pt_BR")
        #expect(normalized(Formatters.distanceString(meters: 5_980, locale: brazil)) == "5,98 km")
        #expect(normalized(Formatters.elevationString(meters: 30, locale: brazil)) == "30 m")
        #expect(normalized(Formatters.stepLengthString(meters: 0.75, locale: brazil)) == "75 cm")
    }

    private func normalized(_ string: String) -> String {
        string.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
    }

    @Test
    func durationFormatterProducesDigits() {
        let result = Formatters.durationString(seconds: 3660)
        #expect(!result.isEmpty)
        #expect(result.rangeOfCharacter(from: .decimalDigits) != nil)
    }

    @Test
    func durationFormatterHandlesZero() {
        let result = Formatters.durationString(seconds: 0)
        #expect(!result.isEmpty)
        #expect(result.contains("0"))
    }

    // iOS keeps Settings > Measurement System as a preference outside the locale identifier: a US-region
    // phone set to Metric reports `en_US` with a metric `measurementSystem`, and `MeasurementFormatter`'s
    // natural scale still picked yards and miles from the identifier. On a simulator configured that way
    // this failed with "3,107mi"; on a default simulator it checks that the unit matches the region.
    @Test
    func distanceFollowsTheDeviceMeasurementPreference() {
        let preferredUnit = UnitLength(forLocale: .autoupdatingCurrent, usage: .road)
        let result = Formatters.distanceString(meters: 5_000)
        #expect(result.hasSuffix(preferredUnit.symbol), "\(result) should be in \(preferredUnit.symbol)")
    }

    // Settings > Number Format is honored by `NumberFormatter` but not by `FormatStyle`, so the ring read
    // "8.000 of 10,000 steps" when counts mixed `formattedSteps` and `.formatted()`.
    @Test
    func progressAccessibilityValueFormatsCountsLikeTheVisibleRing() {
        let value = ActivityTrackingMode.steps.progressAccessibilityValue(count: 12_345, goal: 10_000, percent: 100)
        #expect(value.contains(Formatters.stepCountString(12_345)), "\(value)")
        #expect(value.contains(Formatters.stepCountString(10_000)), "\(value)")
    }

    @Test("Fast template matches fresh MeasurementFormatter byte-for-byte across values and locales")
    func lengthFormattingMatchesFreshMeasurementFormatter() {
        let localeIDs = [
            "en_US", "en_GB", "de_DE", "pt_BR", "fr_FR", "es_ES",
            "en_CA", "ja_JP", "ar_SA", "en_US@measure=metric",
        ]
        var values: [Double] = [
            0.0, -0.0, 0.25, 0.5, 0.75, 0.76, 1.0, 1.25, 1.5, 2.0, 2.5,
            3.5, 9.994, 9.995, 10.0, 12.34, 30.0, 42.195, 99.5, 100.5,
            500.0, 999.4, 999.49, 999.5, 999.6, 1_000.0, 1_234.0, 1_234.56,
            5_000.0, 9_999.9, 10_000.0, 12_345.0, 42_195.0, 100_000.0,
            1_234_567.89,
        ]
        for idx in 0..<70 {
            values.append(Double(idx) * 13.7 + 0.5)
        }

        func freshString(meters: Double, unit: UnitLength, digits: Int, locale: Locale) -> String {
            let formatter = MeasurementFormatter()
            formatter.locale = locale
            formatter.unitStyle = .medium
            formatter.unitOptions = .providedUnit
            formatter.numberFormatter.maximumFractionDigits = digits
            let measurement = Measurement(value: meters, unit: UnitLength.meters)
            return formatter.string(from: unit == .meters ? measurement : measurement.converted(to: unit))
        }

        for id in localeIDs {
            let locale = Locale(identifier: id)
            let roadUnit = UnitLength(forLocale: locale, usage: .road)
            let elevationUnit = UnitLength(forLocale: locale, usage: .general)
            let stepUnit = UnitLength(forLocale: locale, usage: .person)
            let stepDigits = stepUnit == .centimeters ? 0 : 1

            for meters in values {
                let expectedDistance = (roadUnit == .kilometers && meters < 999.5)
                    ? freshString(meters: meters, unit: .meters, digits: 0, locale: locale)
                    : freshString(meters: meters, unit: roadUnit, digits: 2, locale: locale)
                let actualDistance = Formatters.distanceString(meters: meters, locale: locale)
                #expect(actualDistance == expectedDistance, "\(id) distance(\(meters)): \(actualDistance) != \(expectedDistance)")

                let expectedElevation = freshString(meters: meters, unit: elevationUnit, digits: 0, locale: locale)
                let actualElevation = Formatters.elevationString(meters: meters, locale: locale)
                #expect(actualElevation == expectedElevation, "\(id) elevation(\(meters)): \(actualElevation) != \(expectedElevation)")

                let expectedStep = freshString(meters: meters, unit: stepUnit, digits: stepDigits, locale: locale)
                let actualStep = Formatters.stepLengthString(meters: meters, locale: locale)
                #expect(actualStep == expectedStep, "\(id) step(\(meters)): \(actualStep) != \(expectedStep)")
            }
        }
    }

    @Test("DailyStepSummary label cache floors negative reference seconds so pre-epoch UTC dates do not alias")
    func preEpochDailyStepSummaryLabelsStayDistinct() throws {
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        let beforeEpoch = Date(timeIntervalSinceReferenceDate: -0.5)
        let atEpoch = Date(timeIntervalSinceReferenceDate: 0)
        let labelsBefore = DailyStepSummary.formattedLabels(for: beforeEpoch, timeZone: utc)
        let labelsAt = DailyStepSummary.formattedLabels(for: atEpoch, timeZone: utc)
        #expect(labelsBefore.dateString != labelsAt.dateString)
        #expect(labelsBefore.dayName != labelsAt.dayName)
    }
}

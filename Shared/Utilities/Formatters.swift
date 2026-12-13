import Foundation

@MainActor
enum Formatters {
    private static let stepCountFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = .autoupdatingCurrent
        return formatter
    }()

    private static let caloriesFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        formatter.locale = .autoupdatingCurrent
        return formatter
    }()

    private struct LengthPreferences: Equatable {
        let identifier: String
        let measurementSystem: String
        let decimalSeparator: String
        let groupingSeparator: String
    }

    private static var cachedLengths: LengthFormatters?
    private static let localeObserver: any NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: NSLocale.currentLocaleDidChangeNotification,
        object: nil,
        queue: .main
    ) { _ in
        Task { @MainActor in
            Formatters.cachedLengths = nil
        }
    }

    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.zeroFormattingBehavior = [.dropAll]
        formatter.maximumUnitCount = 2
        formatter.calendar = .autoupdatingCurrent
        return formatter
    }()

    static func stepCountString(_ value: Int) -> String {
        stepCountFormatter.string(from: NSNumber(value: value)) ?? "0"
    }

    /// Walking or route distance: meters until the value rounds to 1 km, then kilometers, or miles, as the
    /// region and the Settings > Measurement System preference choose.
    static func distanceString(meters: Double, locale: Locale = .autoupdatingCurrent) -> String {
        let lengths = lengths(for: locale)
        // Compared after rounding, so 999.6 m reads "1 km" rather than "1,000 m".
        if lengths.road.unit == .kilometers, meters < 999.5 {
            return lengths.meters.string(meters)
        }
        return lengths.road.string(meters)
    }

    /// Elevation gain: meters or feet.
    static func elevationString(meters: Double, locale: Locale = .autoupdatingCurrent) -> String {
        lengths(for: locale).elevation.string(meters)
    }

    /// Step length: centimeters or inches.
    static func stepLengthString(meters: Double, locale: Locale = .autoupdatingCurrent) -> String {
        lengths(for: locale).step.string(meters)
    }

    static func caloriesString(_ value: Double) -> String {
        caloriesFormatter.string(from: NSNumber(value: value)) ?? "0"
    }

    static func durationString(seconds: TimeInterval) -> String {
        durationFormatter.string(from: max(seconds, 0)) ?? "0m"
    }

    // iOS keeps Measurement System and Number Format preferences outside the locale identifier.
    private static func lengths(for locale: Locale) -> LengthFormatters {
        _ = localeObserver
        let preferences = LengthPreferences(
            identifier: locale.identifier,
            measurementSystem: locale.measurementSystem.identifier,
            decimalSeparator: locale.decimalSeparator ?? "",
            groupingSeparator: locale.groupingSeparator ?? ""
        )
        if let cachedLengths, cachedLengths.preferences == preferences { return cachedLengths }
        let lengths = LengthFormatters(locale: locale, preferences: preferences)
        cachedLengths = lengths
        return lengths
    }

    private final class LengthFormatters {
        let locale: Locale
        let preferences: LengthPreferences
        lazy var meters = style(.meters, digits: 0)
        lazy var road = style(UnitLength(forLocale: locale, usage: .road), digits: 2)
        lazy var elevation = style(UnitLength(forLocale: locale, usage: .general), digits: 0)
        lazy var step: LengthStyle = {
            let unit = UnitLength(forLocale: locale, usage: .person)
            return style(unit, digits: unit == .centimeters ? 0 : 1)
        }()

        init(locale: Locale, preferences: LengthPreferences) {
            self.locale = locale
            self.preferences = preferences
        }

        private func style(_ unit: UnitLength, digits: Int) -> LengthStyle {
            let formatter = MeasurementFormatter()
            formatter.locale = locale
            formatter.unitStyle = .medium
            formatter.unitOptions = .providedUnit
            formatter.numberFormatter.maximumFractionDigits = digits
            return LengthStyle(unit: unit, formatter: formatter)
        }
    }

    private struct LengthStyle {
        let unit: UnitLength
        let formatter: MeasurementFormatter
        // The visible label and accessibility value often request the same measurement.
        var last: (bits: UInt64, text: String)?

        mutating func string(_ meters: Double) -> String {
            if let last, last.bits == meters.bitPattern { return last.text }
            let measurement = Measurement(value: meters, unit: UnitLength.meters)
            let text = formatter.string(from: unit == .meters ? measurement : measurement.converted(to: unit))
            last = (meters.bitPattern, text)
            return text
        }
    }
}

enum Localization {
    /// Streak length in days, pluralized ("1 day", "2 days"). Shared by the app, watch and widgets.
    ///
    /// Interpolated, not `format(_:)`: `String(format:)` receives the key's `other` form and never applies the
    /// catalog's plural rule, so the watch and widgets rendered "1 days".
    static func streakDays(_ days: Int, locale: Locale? = nil) -> String {
        L10n.localized("\(Int64(days)) days", locale: locale, comment: "Streak length in days")
    }

    /// Weekly widget streak label, "Streak: 1 day". The count is a pluralized `%@` argument because
    /// `format(_:)` drops plural variations.
    static func widgetStreakLabel(_ days: Int, locale: Locale? = nil) -> String {
        String(
            format: L10n.localized(
                "Streak: %@",
                locale: locale,
                comment: "Widget label for streak length; the argument is a pluralized day count such as \"1 day\""
            ),
            locale: locale ?? .autoupdatingCurrent,
            streakDays(days, locale: locale)
        )
    }

    /// Weekly widget accessibility value. `today` and `week` arrive already formatted as counts.
    static func widgetWeeklySummary(
        today: String,
        week: String,
        streakDays days: Int,
        isWheelchair: Bool,
        locale: Locale? = nil
    ) -> String {
        let format = isWheelchair
            ? L10n.localized(
                "%@ pushes today, %@ pushes this week, streak of %@",
                locale: locale,
                comment: "Accessibility value for weekly wheelchair pushes widget; the last argument is a pluralized day count"
            )
            : L10n.localized(
                "%@ steps today, %@ steps this week, streak of %@",
                locale: locale,
                comment: "Accessibility value for weekly steps widget; the last argument is a pluralized day count"
            )
        return String(format: format, locale: locale ?? .autoupdatingCurrent, today, week, streakDays(days, locale: locale))
    }

    static func format(_ key: String.LocalizationValue, comment: StaticString, _ arguments: any CVarArg...) -> String {
        let format = L10n.localized(key, comment: comment)
        return String(format: format, locale: Locale.autoupdatingCurrent, arguments: arguments)
    }
}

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

    private struct LengthPreferences: Hashable {
        let identifier: String
        let measurementSystem: String
        let decimalSeparator: String
        let groupingSeparator: String
    }

    private static var currentLengths: LengthFormatters?
    private static var cachedLengthsByPreferences: [LengthPreferences: LengthFormatters] = [:]
    private static var cachedLengthsOrder: [LengthPreferences] = []
    private static let maxCachedLengthLocales = 8
    private static let localeObserver: any NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: NSLocale.currentLocaleDidChangeNotification,
        object: nil,
        queue: .main
    ) { _ in
        Task { @MainActor in
            Formatters.currentLengths = nil
            Formatters.cachedLengthsByPreferences.removeAll(keepingCapacity: true)
            Formatters.cachedLengthsOrder.removeAll(keepingCapacity: true)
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
        if let currentLengths, currentLengths.preferences == preferences { return currentLengths }
        if let cached = cachedLengthsByPreferences[preferences] { return cached }
        let lengths = LengthFormatters(locale: locale, preferences: preferences)
        if locale == .autoupdatingCurrent {
            currentLengths = lengths
        }
        if cachedLengthsOrder.count >= maxCachedLengthLocales {
            let evicted = cachedLengthsOrder.removeFirst()
            cachedLengthsByPreferences.removeValue(forKey: evicted)
        }
        cachedLengthsByPreferences[preferences] = lengths
        cachedLengthsOrder.append(preferences)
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
            return LengthStyle(unit: unit, digits: digits, formatter: formatter)
        }
    }

    private struct LengthStyle {
        private struct FastTemplate {
            let prefix: String
            let suffix: String
            let decimalSeparator: String
            let groupingSeparator: String?
            let digits: Int
            let intScale: Int64
            let maxValue: Double

            static func make(unit: UnitLength, digits: Int, formatter: MeasurementFormatter) -> FastTemplate? {
                guard let nf = formatter.numberFormatter,
                      (0...2).contains(digits),
                      nf.minimumFractionDigits == 0,
                      nf.roundingMode == .halfEven,
                      nf.groupingSize == 3,
                      nf.secondaryGroupingSize == 0,
                      nf.numberStyle == .decimal else {
                    return nil
                }

                func sample(_ value: Double) -> String {
                    formatter.string(from: Measurement(value: value, unit: unit))
                }

                let s0 = sample(0.0)
                let s1 = sample(1.0)
                let s2 = sample(2.0)
                let s100 = sample(100.0)
                guard let parts0 = splitTemplate(s0, expectedNumber: "0"),
                      s1 == "\(parts0.prefix)1\(parts0.suffix)",
                      s2 == "\(parts0.prefix)2\(parts0.suffix)",
                      s100 == "\(parts0.prefix)100\(parts0.suffix)" else {
                    return nil
                }

                let decimalSeparator = nf.decimalSeparator ?? "."
                if digits > 0 {
                    let s15 = sample(1.5)
                    guard s15 == "\(parts0.prefix)1\(decimalSeparator)5\(parts0.suffix)" else {
                        return nil
                    }
                } else {
                    let s125 = sample(1.25)
                    guard s125 == "\(parts0.prefix)1\(parts0.suffix)" else {
                        return nil
                    }
                }

                var maxValue = 1_000_000_000.0
                if digits == 2 {
                    let s01234 = sample(0.1234)
                    guard s01234 == "\(parts0.prefix)0\(decimalSeparator)12\(parts0.suffix)" else {
                        return nil
                    }
                    let s1234 = sample(12.34)
                    if s1234 != "\(parts0.prefix)12\(decimalSeparator)34\(parts0.suffix)" {
                        maxValue = 10.0
                    }
                } else if digits == 1 {
                    let s1005 = sample(100.5)
                    if s1005 != "\(parts0.prefix)100\(decimalSeparator)5\(parts0.suffix)" {
                        maxValue = 100.0
                    }
                }

                var groupingSeparator: String?
                if maxValue > 1_000.0 {
                    let s1234Int = sample(1_234.0)
                    let groupSep = nf.groupingSeparator ?? ""
                    if nf.usesGroupingSeparator && !groupSep.isEmpty &&
                        s1234Int == "\(parts0.prefix)1\(groupSep)234\(parts0.suffix)" {
                        groupingSeparator = groupSep
                    } else if s1234Int == "\(parts0.prefix)1234\(parts0.suffix)" {
                        let s12345Int = sample(12_345.0)
                        if s12345Int == "\(parts0.prefix)12345\(parts0.suffix)" {
                            groupingSeparator = nil
                        } else if nf.usesGroupingSeparator && !groupSep.isEmpty &&
                            s12345Int == "\(parts0.prefix)12\(groupSep)345\(parts0.suffix)" {
                            // Locales such as es_ES omit grouping for 4-digit numbers and group from 5 digits.
                            groupingSeparator = nil
                            maxValue = min(maxValue, 10_000.0)
                        } else {
                            maxValue = 1_000.0
                        }
                    } else {
                        maxValue = 1_000.0
                    }
                }

                let intScale: Int64 = switch digits {
                case 0: 1
                case 1: 10
                default: 100
                }
                return FastTemplate(
                    prefix: parts0.prefix,
                    suffix: parts0.suffix,
                    decimalSeparator: decimalSeparator,
                    groupingSeparator: groupingSeparator,
                    digits: digits,
                    intScale: intScale,
                    maxValue: maxValue
                )
            }

            private static func splitTemplate(_ sample: String, expectedNumber: String) -> (prefix: String, suffix: String)? {
                guard let range = sample.range(of: expectedNumber) else { return nil }
                let prefix = String(sample[..<range.lowerBound])
                let suffix = String(sample[range.upperBound...])
                guard !prefix.contains(where: \.isNumber), !suffix.contains(where: \.isNumber) else { return nil }
                return (prefix, suffix)
            }

            func format(_ converted: Double) -> String? {
                guard converted.isFinite, converted.sign == .plus, converted < maxValue else { return nil }
                let scaled = converted * Double(intScale)
                let frac = scaled - floor(scaled)
                // Fall back to Foundation near half-way rounding boundaries where decimal vs binary rounding can diverge.
                guard abs(abs(frac) - 0.5) >= 1e-4 else { return nil }
                let roundedScaled = Int64(scaled.rounded(.toNearestOrEven))
                let integerPart = roundedScaled / intScale
                let fractionPart = roundedScaled % intScale
                guard Double(integerPart) < maxValue else { return nil }

                var out = prefix
                if let groupingSeparator, integerPart >= 1_000 {
                    out += Self.formatGrouped(integerPart, separator: groupingSeparator)
                } else {
                    out += String(integerPart)
                }
                if fractionPart > 0 {
                    out += decimalSeparator
                    if digits == 1 {
                        out += String(fractionPart)
                    } else if fractionPart < 10 {
                        out += "0"
                        out += String(fractionPart)
                    } else if fractionPart % 10 == 0 {
                        out += String(fractionPart / 10)
                    } else {
                        out += String(fractionPart)
                    }
                }
                out += suffix
                return out
            }

            private static func formatGrouped(_ value: Int64, separator: String) -> String {
                let raw = Array(String(value).utf8)
                var result = String()
                result.reserveCapacity(raw.count + (raw.count / 3) * separator.utf8.count)
                let count = raw.count
                for idx in 0..<count {
                    if idx > 0 && (count - idx) % 3 == 0 {
                        result += separator
                    }
                    result.unicodeScalars.append(UnicodeScalar(raw[idx]))
                }
                return result
            }
        }

        let unit: UnitLength
        let formatter: MeasurementFormatter
        private let template: FastTemplate?
        // The visible label and accessibility value often request the same measurement.
        var last: (bits: UInt64, text: String)?

        init(unit: UnitLength, digits: Int, formatter: MeasurementFormatter) {
            self.unit = unit
            self.formatter = formatter
            self.template = FastTemplate.make(unit: unit, digits: digits, formatter: formatter)
        }

        mutating func string(_ meters: Double) -> String {
            if let last, last.bits == meters.bitPattern { return last.text }
            let measurement = Measurement(value: meters, unit: UnitLength.meters)
            let converted = unit == .meters ? measurement : measurement.converted(to: unit)
            let text = template?.format(converted.value) ?? formatter.string(from: converted)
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

import Foundation

enum GPXRouteParserError: LocalizedError, Equatable {
    case invalidDocument
    case noRoutePoints
    case fileTooLarge
    case tooManyElements

    /// Convenience used in `WorkoutsView`'s file-importer alert. Keeps the GPX
    /// failure modes localized — without this `LocalizedError` conformance the
    /// system used to surface the meaningless
    /// "The operation couldn't be completed. (AIPedometer.GPXRouteParserError error 0.)".
    var errorDescription: String? {
        switch self {
        case .invalidDocument:
            return L10n.localized(
                "The GPX file isn’t valid. Try exporting it again from your route tool.",
                comment: "GPX import error: malformed XML/GPX document"
            )
        case .noRoutePoints:
            return L10n.localized(
                "We couldn’t find any track or route points in this file.",
                comment: "GPX import error: parse succeeded but no track/route points present"
            )
        case .fileTooLarge:
            return L10n.localized(
                "This GPX file is over the 5 MB import limit. Try a shorter route or simplify the track.",
                comment: "GPX import error: file exceeds the parser size cap"
            )
        case .tooManyElements:
            return L10n.localized(
                "This GPX has too many track points or waypoints for offline import.",
                comment: "GPX import error: file exceeds the parser element caps"
            )
        }
    }
}

enum GPXRouteParser {
    /// Hard cap on GPX file size accepted by the importer. Anything larger is rejected
    /// before we hand bytes to `XMLParser` to avoid memory pressure from hostile input.
    static let maxFileSizeBytes = 5 * 1024 * 1024 // 5 MiB
    /// Cap on track/route points to defend against degenerate inputs that would blow up
    /// distance/elevation math, MapKit preview rendering, and storage size.
    static let maxRoutePoints = 50_000
    /// Cap on waypoint elements parsed; matches `maxRoutePoints` order of magnitude.
    static let maxWaypoints = 5_000
    /// Cap on UTF-8 bytes accumulated for a single element's text node. `shouldResolveExternalEntities`
    /// already blocks XXE, but Foundation still expands *internal* DTD entities — a small file with
    /// nested entity definitions ("billion laughs") or combining-scalar inflation could otherwise
    /// balloon one element's text in memory. Legitimate GPX text nodes are tiny.
    static let maxElementTextCharacters = 1_000_000
    /// Explicit cap on XML element nesting depth to cut off deeply nested markup early alongside libxml2 defaults.
    static let maxElementDepth = 32
    /// Cap on the stored route name. `maxElementTextCharacters` bounds hostile *expansion*, but a
    /// GPX file is an exchange format and its `<name>` is attacker-controlled, so without this the
    /// name reaching storage is bounded only by that 1,000,000-byte ceiling. The name is
    /// JSON-encoded into `UserDefaults` by `ImportedRouteStorage` — reloaded into memory on every
    /// launch — and laid out in full by Core Text on the Workouts tab (`lineLimit` truncates the
    /// display, not the layout), including the view holding the button that removes it.
    static let maxRouteNameCharacters = 200
    /// Plausible elevation band in meters (deepest ocean trench to above Everest, with margin). A
    /// finite but absurd `<ele>` such as -1e308 followed by 1e308 overflows the gain sum to infinity,
    /// which `JSONEncoder` then refuses, so such samples are treated as missing instead.
    static let plausibleElevationMeters: ClosedRange<Double> = -12_000...12_000

    /// Bounds a route name wherever it comes from: a `<name>` element, the filename fallback, or a
    /// route stored by a build that predates the bound. Counts Unicode scalars: one `Character` can
    /// carry any number of combining marks.
    static func boundedRouteName(_ name: String) -> String {
        String(name.unicodeScalars.prefix(maxRouteNameCharacters))
    }

    static func parse(
        data: Data,
        sourceFilename: String,
        now: Date = .now,
        id: UUID = UUID()
    ) throws -> ImportedRoute {
        guard data.count <= maxFileSizeBytes else {
            throw GPXRouteParserError.fileTooLarge
        }

        let delegate = GPXParserDelegate(
            maxRoutePoints: maxRoutePoints,
            maxWaypoints: maxWaypoints,
            maxElementTextCharacters: maxElementTextCharacters,
            maxElementDepth: maxElementDepth
        )
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        // Defense in depth: disable XML external entity resolution and DTD lookup so that a
        // hostile GPX cannot trigger network requests or local file reads via XXE.
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false

        guard parser.parse() else {
            if delegate.abortedForDTD {
                throw GPXRouteParserError.invalidDocument
            }
            if delegate.aborted {
                throw GPXRouteParserError.tooManyElements
            }
            throw GPXRouteParserError.invalidDocument
        }

        if delegate.aborted {
            throw GPXRouteParserError.tooManyElements
        }

        let points = delegate.points
        guard points.count >= 2 else {
            throw GPXRouteParserError.noRoutePoints
        }

        let preview = previewPoints(from: points, segmentStarts: delegate.segmentStarts)
        let fallbackName = boundedRouteName(
            sourceFilename.replacingOccurrences(of: ".gpx", with: "", options: .caseInsensitive)
        )
        return ImportedRoute(
            id: id,
            name: delegate.routeName?.isEmpty == false ? delegate.routeName ?? fallbackName : fallbackName,
            sourceFilename: boundedRouteName(sourceFilename),
            importedAt: now,
            pointCount: points.count,
            waypointCount: delegate.waypointCount,
            distanceMeters: delegate.distanceMeters,
            elevationGainMeters: delegate.elevationGainMeters,
            elevationLossMeters: delegate.elevationLossMeters,
            estimatedDuration: estimatedDuration(
                distanceMeters: delegate.distanceMeters,
                elevationGainMeters: delegate.elevationGainMeters
            ),
            previewPoints: preview.points,
            previewSegmentLengths: preview.segmentLengths
        )
    }

    private static func estimatedDuration(distanceMeters: Double, elevationGainMeters: Double) -> TimeInterval {
        let walkingSeconds = distanceMeters / 1.4
        let climbingPenaltySeconds = elevationGainMeters * 10
        return walkingSeconds + climbingPenaltySeconds
    }

    private static func previewPoints(
        from points: [RouteCoordinate],
        segmentStarts: [Int],
        limit: Int = 160
    ) -> (points: [RouteCoordinate], segmentLengths: [Int]) {
        let indices: [Int]
        if points.count <= limit {
            indices = Array(points.indices)
        } else {
            let stride = Double(points.count - 1) / Double(limit - 1)
            indices = (0..<limit).map { min(Int((Double($0) * stride).rounded()), points.count - 1) }
        }
        var sampledPoints: [RouteCoordinate] = []
        var lengths: [Int] = []
        var segment = 0
        var previousSegment: Int?
        for index in indices {
            while segment + 1 < segmentStarts.count, index >= segmentStarts[segment + 1] {
                segment += 1
            }
            sampledPoints.append(points[index])
            if previousSegment == segment {
                lengths[lengths.count - 1] += 1
            } else {
                lengths.append(1)
            }
            previousSegment = segment
        }
        return (sampledPoints, lengths)
    }

    fileprivate static func distanceMeters(from start: RouteCoordinate, to end: RouteCoordinate) -> Double {
        let earthRadiusMeters = 6_371_000.0
        let startLatitude = start.latitude * .pi / 180
        let endLatitude = end.latitude * .pi / 180
        let deltaLatitude = (end.latitude - start.latitude) * .pi / 180
        let deltaLongitude = (end.longitude - start.longitude) * .pi / 180

        let a = sin(deltaLatitude / 2) * sin(deltaLatitude / 2)
            + cos(startLatitude) * cos(endLatitude)
            * sin(deltaLongitude / 2) * sin(deltaLongitude / 2)
        let clampedA = min(max(a, 0), 1)
        let c = 2 * atan2(sqrt(clampedA), sqrt(1 - clampedA))
        return earthRadiusMeters * c
    }
}

private final class GPXParserDelegate: NSObject, XMLParserDelegate {
    private struct MutablePoint {
        let latitude: Double
        let longitude: Double
        var elevationMeters: Double?
    }

    private let maxRoutePoints: Int
    private let maxWaypoints: Int
    private let maxElementTextCharacters: Int
    private let maxElementDepth: Int

    private var textBuffer = ""
    /// Count accumulated UTF-8 bytes so combining scalars cannot bypass the cap and re-counting is O(1).
    private var textBufferCount = 0
    private var elementDepth = 0
    private var currentPoint: MutablePoint?
    private var waypointDepth = 0
    private var extensionsDepth = 0
    private var startsNewSegment = true
    private var previousPointInSegment: RouteCoordinate?
    private var segmentDistance = 0.0
    private var segmentElevationGain = 0.0
    private var segmentElevationLoss = 0.0

    private(set) var routeName: String?
    private(set) var points: [RouteCoordinate] = []
    private(set) var segmentStarts: [Int] = []
    private(set) var distanceMeters = 0.0
    private(set) var elevationGainMeters = 0.0
    private(set) var elevationLossMeters = 0.0
    private(set) var waypointCount = 0
    private(set) var aborted = false
    private(set) var abortedForDTD = false

    init(
        maxRoutePoints: Int,
        maxWaypoints: Int,
        maxElementTextCharacters: Int,
        maxElementDepth: Int
    ) {
        self.maxRoutePoints = maxRoutePoints
        self.maxWaypoints = maxWaypoints
        self.maxElementTextCharacters = maxElementTextCharacters
        self.maxElementDepth = maxElementDepth
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI _: String?,
        qualifiedName _: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        textBuffer = ""
        textBufferCount = 0
        if aborted || abortedForDTD { return }

        elementDepth += 1
        if elementDepth > maxElementDepth {
            aborted = true
            parser.abortParsing()
            return
        }

        // GPX extensions may reuse core element names in a foreign namespace.
        // Their contents must not replace points or create segment boundaries.
        if extensionsDepth > 0 || elementName == "extensions" {
            extensionsDepth += 1
            return
        }

        switch elementName {
        case "trk", "trkseg", "rte":
            flushSegmentMetrics()
            startsNewSegment = true
            previousPointInSegment = nil
        case "trkpt", "rtept":
            guard let latitude = Self.parseCoordinate(attributeDict["lat"], range: -90...90),
                  let longitude = Self.parseCoordinate(attributeDict["lon"], range: -180...180) else {
                currentPoint = nil
                return
            }
            currentPoint = MutablePoint(latitude: latitude, longitude: longitude)
        case "wpt":
            waypointDepth += 1
            if waypointCount >= maxWaypoints {
                aborted = true
                parser.abortParsing()
                return
            }
            waypointCount += 1
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if aborted || abortedForDTD { return }
        // Bound text accumulation in UTF-8 bytes so combining scalars or internal-entity expansion
        // cannot balloon a single element in memory. Tripping the cap aborts with `.tooManyElements`.
        let chunkCount = string.utf8.count
        guard textBufferCount + chunkCount <= maxElementTextCharacters else {
            aborted = true
            parser.abortParsing()
            return
        }
        textBuffer += string
        textBufferCount += chunkCount
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI _: String?,
        qualifiedName _: String?
    ) {
        if aborted || abortedForDTD { return }
        elementDepth = max(elementDepth - 1, 0)
        if extensionsDepth > 0 {
            extensionsDepth -= 1
            textBuffer = ""
            textBufferCount = 0
            return
        }
        let value = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)

        switch elementName {
        case "name" where routeName == nil && waypointDepth == 0 && !value.isEmpty:
            routeName = GPXRouteParser.boundedRouteName(value)
        case "ele":
            if let elevation = Double(value), GPXRouteParser.plausibleElevationMeters.contains(elevation) {
                currentPoint?.elevationMeters = elevation
            }
        case "trkpt", "rtept":
            if let currentPoint {
                if points.count >= maxRoutePoints {
                    aborted = true
                    parser.abortParsing()
                    self.currentPoint = nil
                    textBuffer = ""
                    textBufferCount = 0
                    return
                }
                let point = RouteCoordinate(
                    latitude: currentPoint.latitude,
                    longitude: currentPoint.longitude,
                    elevationMeters: currentPoint.elevationMeters
                )
                if startsNewSegment {
                    segmentStarts.append(points.count)
                    startsNewSegment = false
                    previousPointInSegment = nil
                } else if let previous = previousPointInSegment {
                    segmentDistance += GPXRouteParser.distanceMeters(from: previous, to: point)
                    if let previousElevation = previous.elevationMeters,
                       let currentElevation = point.elevationMeters {
                        let delta = currentElevation - previousElevation
                        if delta > 0 {
                            segmentElevationGain += delta
                        } else {
                            segmentElevationLoss += abs(delta)
                        }
                    }
                }
                previousPointInSegment = point
                points.append(point)
            }
            currentPoint = nil
        case "wpt":
            waypointDepth = max(waypointDepth - 1, 0)
        case "trk", "trkseg", "rte":
            flushSegmentMetrics()
            startsNewSegment = true
            previousPointInSegment = nil
        default:
            break
        }

        textBuffer = ""
        textBufferCount = 0
    }

    func parserDidEndDocument(_ parser: XMLParser) {
        flushSegmentMetrics()
    }

    private func flushSegmentMetrics() {
        distanceMeters += segmentDistance
        elevationGainMeters += segmentElevationGain
        elevationLossMeters += segmentElevationLoss
        segmentDistance = 0.0
        segmentElevationGain = 0.0
        segmentElevationLoss = 0.0
    }

    func parser(
        _ parser: XMLParser,
        foundAttributeDeclarationWithName _: String,
        forElement _: String,
        type _: String?,
        defaultValue _: String?
    ) {
        abortParsingOnDTD(parser)
    }

    func parser(
        _ parser: XMLParser,
        foundElementDeclarationWithName _: String,
        model _: String
    ) {
        abortParsingOnDTD(parser)
    }

    func parser(
        _ parser: XMLParser,
        foundInternalEntityDeclarationWithName _: String,
        value _: String?
    ) {
        abortParsingOnDTD(parser)
    }

    func parser(
        _ parser: XMLParser,
        foundExternalEntityDeclarationWithName _: String,
        publicID _: String?,
        systemID _: String?
    ) {
        abortParsingOnDTD(parser)
    }

    func parser(
        _ parser: XMLParser,
        foundNotationDeclarationWithName _: String,
        publicID _: String?,
        systemID _: String?
    ) {
        abortParsingOnDTD(parser)
    }

    func parser(
        _ parser: XMLParser,
        foundUnparsedEntityDeclarationWithName _: String,
        publicID _: String?,
        systemID _: String?,
        notationName _: String?
    ) {
        abortParsingOnDTD(parser)
    }

    private func abortParsingOnDTD(_ parser: XMLParser) {
        abortedForDTD = true
        parser.abortParsing()
    }

    private static func parseCoordinate(_ raw: String?, range: ClosedRange<Double>) -> Double? {
        guard let raw, let value = Double(raw), value.isFinite, range.contains(value) else { return nil }
        return value
    }
}

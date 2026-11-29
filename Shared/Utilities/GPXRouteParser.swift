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
    /// Cap on characters accumulated for a single element's text node. `shouldResolveExternalEntities`
    /// already blocks XXE, but Foundation still expands *internal* DTD entities — a small file with
    /// nested entity definitions ("billion laughs") could otherwise balloon one element's text in
    /// memory. Legitimate GPX text nodes (names, elevations, coordinates) are tiny, so this bound is
    /// far above any real value while keeping hostile expansion in check.
    static let maxElementTextCharacters = 1_000_000
    /// Cap on the stored route name. `maxElementTextCharacters` bounds hostile *expansion*, but a
    /// GPX file is an exchange format and its `<name>` is attacker-controlled, so without this the
    /// name reaching storage is bounded only by that 1,000,000-character ceiling. The name is
    /// JSON-encoded into `UserDefaults` by `ImportedRouteStorage` — reloaded into memory on every
    /// launch — and laid out in full by Core Text on the Workouts tab (`lineLimit` truncates the
    /// display, not the layout), including the view holding the button that removes it.
    static let maxRouteNameCharacters = 200
    /// Plausible elevation band in meters (deepest ocean trench to above Everest, with margin). A
    /// finite but absurd `<ele>` such as -1e308 followed by 1e308 overflows the gain sum to infinity,
    /// which `JSONEncoder` then refuses, so such samples are treated as missing instead.
    static let plausibleElevationMeters: ClosedRange<Double> = -12_000...12_000

    /// Bounds a route name wherever it comes from: a `<name>` element, the filename fallback, or a
    /// route stored by a build that predates the bound.
    static func boundedRouteName(_ name: String) -> String {
        String(name.prefix(maxRouteNameCharacters))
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

        let parsed: ParsedGPXDocument
        if let fast = try parseFastUTF8(data: data) {
            parsed = fast
        } else {
            let delegate = GPXParserDelegate(
                maxRoutePoints: maxRoutePoints,
                maxWaypoints: maxWaypoints,
                maxElementTextCharacters: maxElementTextCharacters
            )
            let parser = XMLParser(data: data)
            parser.delegate = delegate
            // Defense in depth: disable XML external entity resolution and DTD lookup so that a
            // hostile GPX cannot trigger network requests or local file reads via XXE.
            parser.shouldResolveExternalEntities = false
            parser.shouldProcessNamespaces = true
            parser.shouldReportNamespacePrefixes = false

            guard parser.parse() else {
                if delegate.aborted {
                    throw GPXRouteParserError.tooManyElements
                }
                throw GPXRouteParserError.invalidDocument
            }

            if delegate.aborted {
                throw GPXRouteParserError.tooManyElements
            }

            parsed = ParsedGPXDocument(
                routeName: delegate.routeName,
                points: delegate.points,
                segmentStarts: delegate.segmentStarts,
                waypointCount: delegate.waypointCount
            )
        }

        let points = parsed.points
        guard points.count >= 2 else {
            throw GPXRouteParserError.noRoutePoints
        }

        var distanceMeters = 0.0
        var elevationGain = 0.0
        var elevationLoss = 0.0
        let segmentStarts = parsed.segmentStarts
        for segmentIndex in segmentStarts.indices {
            let start = segmentStarts[segmentIndex]
            let end = segmentIndex + 1 < segmentStarts.count ? segmentStarts[segmentIndex + 1] : points.count
            let segment = points[start..<end]
            distanceMeters += routeDistance(segment)
            let change = elevationChange(segment)
            elevationGain += change.gain
            elevationLoss += change.loss
        }
        let preview = previewPoints(from: points, segmentStarts: segmentStarts)
        let fallbackName = boundedRouteName(
            sourceFilename.replacingOccurrences(of: ".gpx", with: "", options: .caseInsensitive)
        )
        return ImportedRoute(
            id: id,
            name: parsed.routeName?.isEmpty == false ? parsed.routeName ?? fallbackName : fallbackName,
            sourceFilename: sourceFilename,
            importedAt: now,
            pointCount: points.count,
            waypointCount: parsed.waypointCount,
            distanceMeters: distanceMeters,
            elevationGainMeters: elevationGain,
            elevationLossMeters: elevationLoss,
            estimatedDuration: estimatedDuration(distanceMeters: distanceMeters, elevationGainMeters: elevationGain),
            previewPoints: preview.points,
            previewSegmentLengths: preview.segmentLengths
        )
    }

    private struct ParsedGPXDocument {
        let routeName: String?
        let points: [RouteCoordinate]
        let segmentStarts: [Int]
        let waypointCount: Int
    }

    /// Zero-allocation UTF-8 scanner for clean GPX documents (no DTD/entities/comments/CDATA).
    /// Returns `nil` to fall back to `Foundation.XMLParser` on any construct outside the fast subset
    /// or any syntax anomaly so XXE/entity/malformed-XML behavior remains 100% identical.
    private static func parseFastUTF8(data: Data) throws -> ParsedGPXDocument? {
        try data.withUnsafeBytes { rawBuffer -> ParsedGPXDocument? in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let count = bytes.count
            guard count > 0 else { return nil }

            var index = 0
            // Skip optional UTF-8 BOM; reject UTF-16 BOMs to XMLParser.
            if count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
                index = 3
            } else if count >= 2,
                      (bytes[0] == 0xFE && bytes[1] == 0xFF) || (bytes[0] == 0xFF && bytes[1] == 0xFE) {
                return nil
            }

            // Reject NUL, entity references ('&'), or invalid UTF-8 to XMLParser.
            if let base = bytes.baseAddress {
                if memchr(base, 0x00, count) != nil || memchr(base, 0x26, count) != nil {
                    return nil
                }
                var hasNonASCII = false
                var scan = 0
                while scan < count {
                    if bytes[scan] >= 0x80 {
                        hasNonASCII = true
                        break
                    }
                    scan += 1
                }
                if hasNonASCII && String(bytes: bytes, encoding: .utf8) == nil {
                    return nil
                }
            }

            // Skip leading ASCII whitespace.
            while index < count, isXMLWhitespace(bytes[index]) { index += 1 }

            // Allow one optional leading <?xml ...?> declaration with UTF-8 (or omitted) encoding.
            if index + 5 <= count,
               bytes[index] == 0x3C, bytes[index + 1] == 0x3F, // <?
               bytes[index + 2] == 0x78, bytes[index + 3] == 0x6D, bytes[index + 4] == 0x6C { // xml
                var declEnd = index + 5
                var foundEnd = false
                while declEnd + 1 < count {
                    if bytes[declEnd] == 0x3F && bytes[declEnd + 1] == 0x3E { // ?>
                        foundEnd = true
                        break
                    }
                    declEnd += 1
                }
                guard foundEnd else { return nil }
                if let declStr = String(bytes: bytes[index..<declEnd], encoding: .utf8) {
                    let lower = declStr.lowercased()
                    if lower.contains("encoding"),
                       !lower.contains("\"utf-8\"") && !lower.contains("'utf-8'") {
                        return nil
                    }
                } else {
                    return nil
                }
                index = declEnd + 2
            }

            enum CaptureKind {
                case none
                case name
                case ele
            }

            var tagStack: [(start: Int, end: Int)] = []
            tagStack.reserveCapacity(16)
            var rootCount = 0

            var routeName: String?
            var points: [RouteCoordinate] = []
            points.reserveCapacity(min(count / 64, maxRoutePoints))
            var segmentStarts: [Int] = []
            segmentStarts.reserveCapacity(16)
            var waypointCount = 0

            var currentLat: Double = 0
            var currentLon: Double = 0
            var currentEle: Double?
            var hasCurrentPoint = false

            var waypointDepth = 0
            var extensionsDepth = 0
            var startsNewSegment = true

            var textStart = index
            var textByteCount = 0
            var captureKind: CaptureKind = .none
            var capturedStart = 0
            var capturedEnd = 0
            var hasCapturedText = false

            @inline(__always)
            func handleStartTag(localStart: Int, localEnd: Int, lat: Double?, lon: Double?) throws {
                textByteCount = 0
                hasCapturedText = false
                captureKind = .none

                if extensionsDepth > 0 || matchesASCII(bytes, localStart, localEnd, "extensions") {
                    extensionsDepth += 1
                    return
                }

                let len = localEnd - localStart
                switch len {
                case 3:
                    if matchesASCII(bytes, localStart, localEnd, "trk")
                        || matchesASCII(bytes, localStart, localEnd, "rte") {
                        startsNewSegment = true
                    } else if matchesASCII(bytes, localStart, localEnd, "wpt") {
                        waypointDepth += 1
                        if waypointCount >= maxWaypoints {
                            throw GPXRouteParserError.tooManyElements
                        }
                        waypointCount += 1
                    } else if matchesASCII(bytes, localStart, localEnd, "ele") {
                        if hasCurrentPoint {
                            captureKind = .ele
                        }
                    }
                case 4:
                    if matchesASCII(bytes, localStart, localEnd, "name") {
                        if routeName == nil && waypointDepth == 0 {
                            captureKind = .name
                        }
                    }
                case 5:
                    if matchesASCII(bytes, localStart, localEnd, "trkpt")
                        || matchesASCII(bytes, localStart, localEnd, "rtept") {
                        if let lat, let lon {
                            currentLat = lat
                            currentLon = lon
                            currentEle = nil
                            hasCurrentPoint = true
                        } else {
                            hasCurrentPoint = false
                            currentEle = nil
                        }
                    }
                case 6:
                    if matchesASCII(bytes, localStart, localEnd, "trkseg") {
                        startsNewSegment = true
                    }
                default:
                    break
                }
            }

            @inline(__always)
            func handleEndTag(localStart: Int, localEnd: Int) throws -> Bool {
                if extensionsDepth > 0 {
                    extensionsDepth -= 1
                    textByteCount = 0
                    captureKind = .none
                    hasCapturedText = false
                    return true
                }

                let len = localEnd - localStart
                switch len {
                case 3:
                    if matchesASCII(bytes, localStart, localEnd, "ele") {
                        if hasCurrentPoint, hasCapturedText,
                           let elevation = parseASCIIDouble(bytes, capturedStart, capturedEnd),
                           elevation.isFinite,
                           plausibleElevationMeters.contains(elevation) {
                            currentEle = elevation
                        }
                    } else if matchesASCII(bytes, localStart, localEnd, "wpt") {
                        waypointDepth = max(waypointDepth - 1, 0)
                    } else if matchesASCII(bytes, localStart, localEnd, "trk")
                                || matchesASCII(bytes, localStart, localEnd, "rte") {
                        startsNewSegment = true
                    }
                case 4:
                    if matchesASCII(bytes, localStart, localEnd, "name") {
                        if routeName == nil && waypointDepth == 0 && hasCapturedText {
                            guard let raw = String(bytes: bytes[capturedStart..<capturedEnd], encoding: .utf8) else {
                                return false
                            }
                            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty {
                                routeName = boundedRouteName(trimmed)
                            }
                        }
                    }
                case 5:
                    if matchesASCII(bytes, localStart, localEnd, "trkpt")
                        || matchesASCII(bytes, localStart, localEnd, "rtept") {
                        if hasCurrentPoint {
                            if points.count >= maxRoutePoints {
                                throw GPXRouteParserError.tooManyElements
                            }
                            if startsNewSegment {
                                segmentStarts.append(points.count)
                                startsNewSegment = false
                            }
                            points.append(RouteCoordinate(
                                latitude: currentLat,
                                longitude: currentLon,
                                elevationMeters: currentEle
                            ))
                        }
                        hasCurrentPoint = false
                        currentEle = nil
                    }
                case 6:
                    if matchesASCII(bytes, localStart, localEnd, "trkseg") {
                        startsNewSegment = true
                    }
                default:
                    break
                }

                textByteCount = 0
                captureKind = .none
                hasCapturedText = false
                return true
            }

            while index < count {
                // Fast scan to next '<' using memchr.
                let nextLT: Int
                if let base = bytes.baseAddress,
                   let found = memchr(base.advanced(by: index), 0x3C, count - index) {
                    nextLT = base.distance(to: UnsafePointer(found.assumingMemoryBound(to: UInt8.self)))
                } else {
                    // Trailing text after final tag: must be whitespace only.
                    while index < count {
                        if !isXMLWhitespace(bytes[index]) { return nil }
                        index += 1
                    }
                    break
                }

                // Process text between textStart..<nextLT.
                if nextLT > textStart {
                    if tagStack.isEmpty {
                        var cursor = textStart
                        while cursor < nextLT {
                            if !isXMLWhitespace(bytes[cursor]) { return nil }
                            cursor += 1
                        }
                    } else {
                        let spanLen = nextLT - textStart
                        textByteCount += spanLen
                        if textByteCount > maxElementTextCharacters {
                            throw GPXRouteParserError.tooManyElements
                        }
                        if captureKind != .none {
                            if !hasCapturedText {
                                capturedStart = textStart
                                capturedEnd = nextLT
                                hasCapturedText = true
                            } else if capturedEnd == textStart {
                                capturedEnd = nextLT
                            } else {
                                // Interleaved child element inside <name>/<ele>: defer to XMLParser.
                                return nil
                            }
                        }
                    }
                }

                // Now at '<' (index == nextLT).
                index = nextLT + 1
                guard index < count else { return nil }
                let firstAfterLT = bytes[index]

                // Reject '<!' (DOCTYPE/ENTITY/CDATA/comments) and '<?' (PI) to XMLParser.
                if firstAfterLT == 0x21 || firstAfterLT == 0x3F {
                    return nil
                }

                if firstAfterLT == 0x2F { // Closing tag: </name>
                    index += 1
                    let nameStart = index
                    var colonPos = -1
                    while index < count {
                        let byte = bytes[index]
                        if byte == 0x3E || isXMLWhitespace(byte) { break } // '>' or ws
                        if byte == 0x3A { colonPos = index } // ':'
                        index += 1
                    }
                    let nameEnd = index
                    guard nameEnd > nameStart else { return nil }
                    while index < count, isXMLWhitespace(bytes[index]) { index += 1 }
                    guard index < count, bytes[index] == 0x3E else { return nil } // '>'
                    index += 1

                    guard let openTag = tagStack.popLast() else { return nil }
                    let openLen = openTag.end - openTag.start
                    guard openLen == (nameEnd - nameStart) else { return nil }
                    if let base = bytes.baseAddress,
                       memcmp(base.advanced(by: openTag.start), base.advanced(by: nameStart), openLen) != 0 {
                        return nil
                    }

                    let localStart = colonPos >= 0 ? colonPos + 1 : nameStart
                    guard try handleEndTag(localStart: localStart, localEnd: nameEnd) else { return nil }
                    textStart = index
                    continue
                }

                // Opening or self-closing tag.
                if tagStack.isEmpty {
                    rootCount += 1
                    if rootCount > 1 { return nil }
                }
                let nameStart = index
                var colonPos = -1
                while index < count {
                    let byte = bytes[index]
                    if byte == 0x3E || byte == 0x2F || isXMLWhitespace(byte) { break }
                    if byte == 0x3C { return nil }
                    if byte == 0x3A { colonPos = index }
                    index += 1
                }
                let nameEnd = index
                guard nameEnd > nameStart else { return nil }
                let localStart = colonPos >= 0 ? colonPos + 1 : nameStart
                let localEnd = nameEnd
                let isPointTag = extensionsDepth == 0
                    && (localEnd - localStart == 5)
                    && (matchesASCII(bytes, localStart, localEnd, "trkpt")
                        || matchesASCII(bytes, localStart, localEnd, "rtept"))

                var latValue: Double?
                var lonValue: Double?
                var sawLat = false
                var sawLon = false
                var isSelfClosing = false

                // Scan attributes until '>' or '/>'.
                while index < count {
                    let hadWS = isXMLWhitespace(bytes[index])
                    while index < count, isXMLWhitespace(bytes[index]) { index += 1 }
                    guard index < count else { return nil }
                    let ch = bytes[index]
                    if ch == 0x3E { // '>'
                        index += 1
                        break
                    }
                    if ch == 0x2F { // '/>'
                        guard index + 1 < count, bytes[index + 1] == 0x3E else { return nil }
                        isSelfClosing = true
                        index += 2
                        break
                    }
                    guard hadWS else { return nil }

                    let attrNameStart = index
                    while index < count {
                        let byte = bytes[index]
                        if byte == 0x3D || isXMLWhitespace(byte) { break } // '='
                        if byte == 0x3C || byte == 0x3E || byte == 0x2F { return nil }
                        index += 1
                    }
                    let attrNameEnd = index
                    guard attrNameEnd > attrNameStart else { return nil }
                    while index < count, isXMLWhitespace(bytes[index]) { index += 1 }
                    guard index < count, bytes[index] == 0x3D else { return nil } // '='
                    index += 1
                    while index < count, isXMLWhitespace(bytes[index]) { index += 1 }
                    guard index < count else { return nil }
                    let quote = bytes[index]
                    guard quote == 0x22 || quote == 0x27 else { return nil } // '"' or '\''
                    index += 1
                    let valStart = index
                    while index < count, bytes[index] != quote {
                        if bytes[index] == 0x3C { return nil }
                        index += 1
                    }
                    guard index < count else { return nil }
                    let valEnd = index
                    index += 1

                    if isPointTag {
                        let attrLen = attrNameEnd - attrNameStart
                        if attrLen == 3 {
                            if bytes[attrNameStart] == 0x6C && bytes[attrNameStart + 1] == 0x61 && bytes[attrNameStart + 2] == 0x74 { // lat
                                if sawLat { return nil }
                                sawLat = true
                                if let value = parseASCIIDouble(bytes, valStart, valEnd),
                                   value.isFinite, (-90.0...90.0).contains(value) {
                                    latValue = value
                                }
                            } else if bytes[attrNameStart] == 0x6C && bytes[attrNameStart + 1] == 0x6F && bytes[attrNameStart + 2] == 0x6E { // lon
                                if sawLon { return nil }
                                sawLon = true
                                if let value = parseASCIIDouble(bytes, valStart, valEnd),
                                   value.isFinite, (-180.0...180.0).contains(value) {
                                    lonValue = value
                                }
                            }
                        }
                    }
                }

                try handleStartTag(localStart: localStart, localEnd: localEnd, lat: latValue, lon: lonValue)
                if isSelfClosing {
                    guard try handleEndTag(localStart: localStart, localEnd: localEnd) else { return nil }
                } else {
                    tagStack.append((nameStart, nameEnd))
                }
                textStart = index
            }

            guard tagStack.isEmpty, rootCount == 1 else { return nil }
            return ParsedGPXDocument(
                routeName: routeName,
                points: points,
                segmentStarts: segmentStarts,
                waypointCount: waypointCount
            )
        }
    }

    @inline(__always)
    private static func isXMLWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    @inline(__always)
    private static func matchesASCII(
        _ bytes: UnsafeBufferPointer<UInt8>,
        _ start: Int,
        _ end: Int,
        _ literal: StaticString
    ) -> Bool {
        let len = end - start
        guard len == literal.utf8CodeUnitCount, let base = bytes.baseAddress else { return false }
        return memcmp(base.advanced(by: start), literal.utf8Start, len) == 0
    }

    private static let pow10Table: [Double] = [
        1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7,
        1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15
    ]

    /// Fast exact ASCII decimal parser for coordinates/elevations (<=15 significant digits),
    /// falling back to `Double(String)` for scientific notation or >15 significant digits.
    @inline(__always)
    private static func parseASCIIDouble(
        _ bytes: UnsafeBufferPointer<UInt8>,
        _ rawStart: Int,
        _ rawEnd: Int
    ) -> Double? {
        var start = rawStart
        var end = rawEnd
        while start < end, isXMLWhitespace(bytes[start]) { start += 1 }
        while end > start, isXMLWhitespace(bytes[end - 1]) { end -= 1 }
        guard start < end else { return nil }

        var idx = start
        var negative = false
        if bytes[idx] == 0x2D { // '-'
            negative = true
            idx += 1
        } else if bytes[idx] == 0x2B { // '+'
            idx += 1
        }
        guard idx < end else { return nil }

        var mantissa: UInt64 = 0
        var sigDigits = 0
        var fracDigits = 0
        var sawDot = false
        var sawDigit = false
        var fallback = false

        while idx < end {
            let b = bytes[idx]
            if b >= 0x30 && b <= 0x39 {
                sawDigit = true
                let digit = UInt64(b - 0x30)
                if sigDigits > 0 || digit != 0 {
                    sigDigits += 1
                    if sigDigits > 15 {
                        fallback = true
                        break
                    }
                    mantissa = mantissa &* 10 &+ digit
                }
                if sawDot {
                    fracDigits += 1
                    if fracDigits > 15 {
                        fallback = true
                        break
                    }
                }
            } else if b == 0x2E && !sawDot { // '.'
                sawDot = true
            } else {
                fallback = true
                break
            }
            idx += 1
        }

        if !fallback && sawDigit {
            let magnitude = Double(mantissa) / pow10Table[fracDigits]
            return negative ? -magnitude : magnitude
        }

        guard let text = String(bytes: bytes[start..<end], encoding: .utf8) else { return nil }
        return Double(text)
    }

    private static func routeDistance(_ points: ArraySlice<RouteCoordinate>) -> Double {
        zip(points, points.dropFirst()).reduce(0) { total, pair in
            total + distanceMeters(from: pair.0, to: pair.1)
        }
    }

    private static func elevationChange(_ points: ArraySlice<RouteCoordinate>) -> (gain: Double, loss: Double) {
        zip(points, points.dropFirst()).reduce(into: (gain: 0.0, loss: 0.0)) { totals, pair in
            guard let previous = pair.0.elevationMeters, let current = pair.1.elevationMeters else { return }
            let delta = current - previous
            if delta > 0 {
                totals.gain += delta
            } else {
                totals.loss += abs(delta)
            }
        }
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

    private static func distanceMeters(from start: RouteCoordinate, to end: RouteCoordinate) -> Double {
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

    private var textBuffer = ""
    /// `String.count` walks the whole string, so re-counting the buffer on every callback was O(n²).
    private var textBufferCount = 0
    private var currentPoint: MutablePoint?
    private var waypointDepth = 0
    private var extensionsDepth = 0
    private var startsNewSegment = true

    private(set) var routeName: String?
    private(set) var points: [RouteCoordinate] = []
    private(set) var segmentStarts: [Int] = []
    private(set) var waypointCount = 0
    private(set) var aborted = false

    init(maxRoutePoints: Int, maxWaypoints: Int, maxElementTextCharacters: Int) {
        self.maxRoutePoints = maxRoutePoints
        self.maxWaypoints = maxWaypoints
        self.maxElementTextCharacters = maxElementTextCharacters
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
        if aborted { return }

        // GPX extensions may reuse core element names in a foreign namespace.
        // Their contents must not replace points or create segment boundaries.
        if extensionsDepth > 0 || elementName == "extensions" {
            extensionsDepth += 1
            return
        }

        switch elementName {
        case "trk", "trkseg", "rte":
            startsNewSegment = true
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
        if aborted { return }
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
        if aborted { return }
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
                if startsNewSegment {
                    segmentStarts.append(points.count)
                    startsNewSegment = false
                }
                points.append(RouteCoordinate(
                    latitude: currentPoint.latitude,
                    longitude: currentPoint.longitude,
                    elevationMeters: currentPoint.elevationMeters
                ))
            }
            currentPoint = nil
        case "wpt":
            waypointDepth = max(waypointDepth - 1, 0)
        case "trk", "trkseg", "rte":
            startsNewSegment = true
        default:
            break
        }

        textBuffer = ""
        textBufferCount = 0
    }

    private static func parseCoordinate(_ raw: String?, range: ClosedRange<Double>) -> Double? {
        guard let raw, let value = Double(raw), value.isFinite, range.contains(value) else { return nil }
        return value
    }
}

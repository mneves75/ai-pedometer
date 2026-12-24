import Foundation
import Testing

@testable import AIPedometer

struct GPXRouteParserTests {
    @Test("Foreign GPX extensions cannot change core route geometry", arguments: ["trk", "trkseg", "rte"], [false, true])
    func foreignExtensionsPreserveGeometry(boundaryName: String, prefixedExtensions: Bool) throws {
        let extensionsName = prefixedExtensions ? "g:extensions" : "extensions"
        let route = try GPXRouteParser.parse(data: Data("""
        <gpx xmlns="http://www.topografix.com/GPX/1/1" version="1.1" creator="AIPedometerTests">
        <metadata><name>Continuous route</name></metadata>
        <trk><trkseg>
        <trkpt lat="0" lon="0"><ele>10</ele></trkpt>
        <trkpt lat="0" lon="0.001"><ele>15</ele>
          <\(extensionsName) xmlns:g="http://www.topografix.com/GPX/1/1"><\(boundaryName) xmlns="urn:synthetic-gpx-extension">
            <name>Extension name</name><ele>1000</ele>
          </\(boundaryName)></\(extensionsName)>
        </trkpt>
        </trkseg></trk></gpx>
        """.utf8), sourceFilename: "extended.gpx")
        #expect(route.name == "Continuous route")
        #expect(route.pointCount == 2)
        #expect(abs(route.distanceMeters - 111.194927) < 0.001)
        #expect(route.elevationGainMeters == 5)
        #expect(route.previewSegments.count == 1)
    }

    @Test("Disconnected GPX spans do not contribute connecting distance or elevation")
    func disconnectedSpansExcludeGaps() throws {
        for containers in [
            ("<trk><trkseg>", "</trkseg><trkseg>", "</trkseg></trk>"),
            ("<trk><trkseg>", "</trkseg></trk><trk><trkseg>", "</trkseg></trk>"),
            ("<rte>", "</rte><rte>", "</rte>")
        ] {
            let pointTag = containers.0 == "<rte>" ? "rtept" : "trkpt"
            let route = try GPXRouteParser.parse(data: Data("""
            <gpx version="1.1">\(containers.0)
            <\(pointTag) lat="0" lon="0"><ele>0</ele></\(pointTag)>
            <\(pointTag) lat="0" lon="0.001"><ele>10</ele></\(pointTag)>
            \(containers.1)
            <\(pointTag) lat="0" lon="1"><ele>1000</ele></\(pointTag)>
            <\(pointTag) lat="0" lon="1.001"><ele>1005</ele></\(pointTag)>
            \(containers.2)</gpx>
            """.utf8), sourceFilename: "disconnected.gpx")
            #expect(abs(route.distanceMeters - 222.389853) < 0.001)
            #expect(route.elevationGainMeters == 15)
            #expect(route.elevationLossMeters == 0)
            #expect(route.estimatedDuration < 310)
            let stored = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(route)) as? [String: Any])
            #expect(stored["previewSegmentLengths"] as? [Int] == [2, 2])
        }
    }

    @Test("Sampling many disconnected spans keeps the preview point budget and boundaries")
    func disconnectedPreviewRemainsBounded() throws {
        let segments = (0..<200).map { index in
            "<trkseg><trkpt lat=\"0\" lon=\"\(Double(index) / 1_000)\" /><trkpt lat=\"0\" lon=\"\(Double(index) / 1_000 + 0.00001)\" /></trkseg>"
        }.joined()
        let route = try GPXRouteParser.parse(
            data: Data("<gpx version=\"1.1\"><trk>\(segments)</trk></gpx>".utf8),
            sourceFilename: "many-spans.gpx"
        )
        #expect(route.previewPoints.count <= 160)
        let stored = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(route)) as? [String: Any])
        let lengths = try #require(stored["previewSegmentLengths"] as? [Int])
        #expect(lengths.reduce(0, +) == route.previewPoints.count)
        #expect(lengths.allSatisfy { $0 <= 2 })

        var legacy = stored
        legacy.removeValue(forKey: "previewSegmentLengths")
        let decoded = try JSONDecoder().decode(ImportedRoute.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(decoded.previewPoints == route.previewPoints)
        #expect(decoded.id == route.id)
    }

    @Test
    func parsesTrackPointsWaypointsAndElevation() throws {
        let data = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="AIPedometerTests">
          <metadata><name>Hill Loop</name></metadata>
          <wpt lat="37.33182" lon="-122.03118"><name>Trailhead</name></wpt>
          <trk>
            <name>Track name should not replace metadata</name>
            <trkseg>
              <trkpt lat="37.33182" lon="-122.03118"><ele>10</ele></trkpt>
              <trkpt lat="37.33282" lon="-122.03218"><ele>25</ele></trkpt>
              <trkpt lat="37.33382" lon="-122.03318"><ele>18</ele></trkpt>
            </trkseg>
          </trk>
        </gpx>
        """.utf8)

        let route = try GPXRouteParser.parse(
            data: data,
            sourceFilename: "hill-loop.gpx",
            now: Date(timeIntervalSince1970: 1_000),
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        )

        #expect(route.name == "Hill Loop")
        #expect(route.sourceFilename == "hill-loop.gpx")
        #expect(route.pointCount == 3)
        #expect(route.waypointCount == 1)
        #expect(route.elevationGainMeters == 15)
        #expect(route.elevationLossMeters == 7)
        #expect(route.distanceMeters > 250)
        #expect(route.estimatedDuration > 0)
        #expect(route.previewPoints.count == 3)
    }

    @Test
    func rejectsGPXWithoutRoutePoints() throws {
        let data = Data("""
        <gpx version="1.1"><wpt lat="37.33182" lon="-122.03118" /></gpx>
        """.utf8)

        #expect(throws: GPXRouteParserError.noRoutePoints) {
            _ = try GPXRouteParser.parse(data: data, sourceFilename: "empty.gpx")
        }
    }

    @Test("rejects GPX payloads larger than the configured size limit")
    func rejectsOversizedGPX() throws {
        let oversized = Data(count: GPXRouteParser.maxFileSizeBytes + 1)
        #expect(throws: GPXRouteParserError.fileTooLarge) {
            _ = try GPXRouteParser.parse(data: oversized, sourceFilename: "huge.gpx")
        }
    }

    @Test("rejects GPX with too many track points")
    func rejectsTooManyTrackPoints() throws {
        let pointCount = GPXRouteParser.maxRoutePoints + 100
        var body = "<?xml version=\"1.0\"?><gpx version=\"1.1\"><trk><trkseg>"
        body.reserveCapacity(pointCount * 64)
        for index in 0..<pointCount {
            let lat = 37.0 + Double(index) * 0.000001
            body += "<trkpt lat=\"\(lat)\" lon=\"-122.0\"><ele>10</ele></trkpt>"
        }
        body += "</trkseg></trk></gpx>"

        #expect(throws: GPXRouteParserError.tooManyElements) {
            _ = try GPXRouteParser.parse(data: Data(body.utf8), sourceFilename: "many.gpx")
        }
    }

    @Test("ignores track points with non-finite or out-of-range coordinates")
    func ignoresInvalidCoordinates() throws {
        let data = Data("""
        <?xml version="1.0"?>
        <gpx version="1.1">
          <trk><trkseg>
            <trkpt lat="nan" lon="-122.0"><ele>10</ele></trkpt>
            <trkpt lat="91.0" lon="0.0"><ele>10</ele></trkpt>
            <trkpt lat="0.0" lon="181.0"><ele>10</ele></trkpt>
            <trkpt lat="37.33182" lon="-122.03118"><ele>10</ele></trkpt>
            <trkpt lat="37.33282" lon="-122.03218"><ele>15</ele></trkpt>
          </trkseg></trk>
        </gpx>
        """.utf8)

        let route = try GPXRouteParser.parse(data: data, sourceFilename: "noisy.gpx")
        #expect(route.pointCount == 2)
        #expect(route.distanceMeters > 0)
        #expect(route.previewPoints.allSatisfy { (-90.0...90.0).contains($0.latitude) })
        #expect(route.previewPoints.allSatisfy { (-180.0...180.0).contains($0.longitude) })
    }

    @Test("ignores non-finite elevation values")
    func ignoresInvalidElevations() throws {
        let data = Data("""
        <?xml version="1.0"?>
        <gpx version="1.1">
          <trk><trkseg>
            <trkpt lat="37.33182" lon="-122.03118"><ele>nan</ele></trkpt>
            <trkpt lat="37.33282" lon="-122.03218"><ele>inf</ele></trkpt>
            <trkpt lat="37.33382" lon="-122.03318"><ele>15</ele></trkpt>
          </trkseg></trk>
        </gpx>
        """.utf8)

        let route = try GPXRouteParser.parse(data: data, sourceFilename: "elev.gpx")
        #expect(route.elevationGainMeters.isFinite)
        #expect(route.elevationLossMeters.isFinite)
    }

    @Test("disables external entity resolution to defend against XXE")
    func disablesExternalEntities() throws {
        let canary = "AIPedometerExternalEntityCanary-\(UUID().uuidString)"
        let canaryURL = try writeTemporaryGPX(filename: "external-entity-canary.txt", contents: canary)
        defer { try? FileManager.default.removeItem(at: canaryURL.deletingLastPathComponent()) }
        #expect(try String(contentsOf: canaryURL, encoding: .utf8) == canary)

        // Rejection or safe ignoring is acceptable; resolving the readable file's contents is not.
        let data = Data("""
        <?xml version="1.0"?>
        <!DOCTYPE foo [ <!ENTITY xxe SYSTEM "\(canaryURL.absoluteString)"> ]>
        <gpx version="1.1">
          <metadata><name>&xxe;</name></metadata>
          <trk><trkseg>
            <trkpt lat="37.33182" lon="-122.03118"><ele>10</ele></trkpt>
            <trkpt lat="37.33282" lon="-122.03218"><ele>15</ele></trkpt>
          </trkseg></trk>
        </gpx>
        """.utf8)

        do {
            let route = try GPXRouteParser.parse(data: data, sourceFilename: "xxe.gpx")
            #expect(!route.name.contains(canary))
        } catch GPXRouteParserError.invalidDocument {
            // Acceptable: parser rejected the document outright once entity resolution is off.
        }
    }

    @Test("rejects nested internal-entity amplification in text and attributes", arguments: [
        "<metadata><name>&lol9;</name></metadata>",
        "<wpt lat=\"&lol9;\" lon=\"-122.03118\"/>",
    ])
    func rejectsBillionLaughs(body: String) {
        // Ten levels of tenfold entities would expand to 3 GB. Darwin's XML parser stops entity
        // amplification itself (measured: error 111 in about a millisecond); this pins that
        // behavior, because the element-text cap below does not bound attribute values.
        var entities = #"<!ENTITY lol0 "lollollollollollollollollollol">"# + "\n"
        for level in 1...9 {
            entities += "<!ENTITY lol\(level) \"" + String(repeating: "&lol\(level - 1);", count: 10) + "\">\n"
        }
        let data = Data("""
        <?xml version="1.0"?>
        <!DOCTYPE gpx [
        \(entities)]>
        <gpx version="1.1">
          \(body)
          <trk><trkseg>
            <trkpt lat="37.33182" lon="-122.03118"><ele>10</ele></trkpt>
            <trkpt lat="37.33282" lon="-122.03218"><ele>15</ele></trkpt>
          </trkseg></trk>
        </gpx>
        """.utf8)

        #expect(throws: GPXRouteParserError.invalidDocument) {
            _ = try GPXRouteParser.parse(data: data, sourceFilename: "billion-laughs.gpx")
        }
    }

    @Test("aborts when a single element's text exceeds the accumulation cap (internal-entity expansion guard)")
    func rejectsOversizedElementText() throws {
        // shouldResolveExternalEntities=false blocks XXE, but Foundation still expands internal
        // DTD entities. A small file whose text balloons past the cap must abort rather than
        // accumulate unbounded memory. The payload stays under the 5 MB file cap so we exercise
        // the text-accumulation guard specifically, not the file-size guard.
        let hugeText = String(repeating: "A", count: GPXRouteParser.maxElementTextCharacters + 1)
        let data = Data("""
        <?xml version="1.0"?>
        <gpx version="1.1">
          <metadata><name>\(hugeText)</name></metadata>
          <trk><trkseg>
            <trkpt lat="37.33182" lon="-122.03118"><ele>10</ele></trkpt>
            <trkpt lat="37.33282" lon="-122.03218"><ele>15</ele></trkpt>
          </trkseg></trk>
        </gpx>
        """.utf8)

        #expect(data.count <= GPXRouteParser.maxFileSizeBytes)
        #expect(throws: GPXRouteParserError.tooManyElements) {
            _ = try GPXRouteParser.parse(data: data, sourceFilename: "billion-laughs.gpx")
        }
    }

    @Test("finite but physically impossible elevations cannot overflow route totals")
    func ignoresPhysicallyImpossibleElevations() throws {
        let data = Data("""
        <?xml version="1.0"?>
        <gpx version="1.1">
          <trk><trkseg>
            <trkpt lat="37.33182" lon="-122.03118"><ele>-1e308</ele></trkpt>
            <trkpt lat="37.33282" lon="-122.03218"><ele>1e308</ele></trkpt>
            <trkpt lat="37.33382" lon="-122.03318"><ele>100</ele></trkpt>
            <trkpt lat="37.33482" lon="-122.03418"><ele>8848</ele></trkpt>
          </trkseg></trk>
        </gpx>
        """.utf8)

        let route = try GPXRouteParser.parse(data: data, sourceFilename: "extreme.gpx")
        #expect(route.elevationGainMeters.isFinite)
        #expect(route.estimatedDuration.isFinite)
        // Real summit data stays usable: only the impossible samples are dropped.
        #expect(route.elevationGainMeters == 8748)
        #expect(route.elevationLossMeters == 0)
        #expect(throws: Never.self) { try ImportedRouteStorage.save(route, defaults: TestUserDefaults().defaults) }
    }

    @Test("a route name taken from a long filename is bounded like a <name>")
    func boundsFilenameFallbackRouteName() throws {
        let data = Data("""
        <?xml version="1.0"?>
        <gpx version="1.1"><trk><trkseg>
          <trkpt lat="37.33182" lon="-122.03118"/><trkpt lat="37.33282" lon="-122.03218"/>
        </trkseg></trk></gpx>
        """.utf8)
        let filename = String(repeating: "B", count: 250) + ".gpx"

        let route = try GPXRouteParser.parse(data: data, sourceFilename: filename)
        #expect(route.name.count == 200)
    }

    @Test("routes saved by older builds load with the same name bound")
    func loadBoundsLegacyStoredRouteName() throws {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }
        let legacy = ImportedRoute(
            id: UUID(),
            name: String(repeating: "C", count: 5_000),
            sourceFilename: "legacy.gpx",
            importedAt: Date(timeIntervalSince1970: 2_000),
            pointCount: 2,
            waypointCount: 0,
            distanceMeters: 500,
            elevationGainMeters: 5,
            elevationLossMeters: 2,
            estimatedDuration: 360,
            previewPoints: []
        )
        testDefaults.defaults.set(try JSONEncoder().encode(legacy), forKey: "importedRouteUnderTest")

        let loaded = try #require(ImportedRouteStorage.load(defaults: testDefaults.defaults, key: "importedRouteUnderTest"))
        #expect(loaded.name.count == 200)
        #expect(loaded.id == legacy.id)
        #expect(loaded.distanceMeters == legacy.distanceMeters)
    }

    @Test
    func savesLoadsAndClearsImportedRoute() throws {
        let suiteName = "ImportedRouteStorageTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let route = ImportedRoute(
            id: UUID(),
            name: "Saved Route",
            sourceFilename: "saved.gpx",
            importedAt: Date(timeIntervalSince1970: 2_000),
            pointCount: 2,
            waypointCount: 0,
            distanceMeters: 500,
            elevationGainMeters: 5,
            elevationLossMeters: 2,
            estimatedDuration: 360,
            previewPoints: [
                RouteCoordinate(latitude: 1, longitude: 1, elevationMeters: 1),
                RouteCoordinate(latitude: 2, longitude: 2, elevationMeters: 2)
            ]
        )

        try ImportedRouteStorage.save(route, defaults: defaults)
        #expect(ImportedRouteStorage.load(defaults: defaults) == route)

        ImportedRouteStorage.clear(defaults: defaults)
        #expect(ImportedRouteStorage.load(defaults: defaults) == nil)
    }

    @Test("GPXRouteImporter saves a valid GPX route through one interface")
    func importerSavesValidGPXRoute() throws {
        let suiteName = "GPXRouteImporterTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let routeURL = try writeTemporaryGPX(
            filename: "trail.gpx",
            contents: """
            <?xml version="1.0" encoding="UTF-8"?>
            <gpx version="1.1">
              <metadata><name>Trail</name></metadata>
              <trk><trkseg>
                <trkpt lat="37.33182" lon="-122.03118"><ele>10</ele></trkpt>
                <trkpt lat="37.33282" lon="-122.03218"><ele>15</ele></trkpt>
              </trkseg></trk>
            </gpx>
            """
        )
        defer { try? FileManager.default.removeItem(at: routeURL.deletingLastPathComponent()) }

        let route = try GPXRouteImporter.importRoute(from: routeURL, defaults: defaults)

        #expect(route.name == "Trail")
        #expect(route.sourceFilename == "trail.gpx")
        #expect(ImportedRouteStorage.load(defaults: defaults) == route)
    }

    @Test("GPXRouteImporter rejects oversized files before storage")
    func importerRejectsOversizedFileBeforeStorage() throws {
        let suiteName = "GPXRouteImporterTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let routeURL = try writeTemporaryGPX(
            filename: "huge.gpx",
            data: Data(count: GPXRouteParser.maxFileSizeBytes + 1)
        )
        defer { try? FileManager.default.removeItem(at: routeURL.deletingLastPathComponent()) }

        #expect(throws: GPXRouteParserError.fileTooLarge) {
            _ = try GPXRouteImporter.importRoute(from: routeURL, defaults: defaults)
        }
        #expect(ImportedRouteStorage.load(defaults: defaults) == nil)
    }

    // MARK: - Localized error descriptions (2026-05-19 audit)

    @Test("GPXRouteParserError surfaces human-readable, localized messages")
    func gpxRouteParserErrorIsLocalized() {
        // The file-importer alert in WorkoutsView reads `error.localizedDescription`.
        // Without `LocalizedError` conformance Cocoa returned
        // "The operation couldn't be completed. (AIPedometer.GPXRouteParserError error 0.)"
        // and the user had no idea what failed. These checks make sure every case carries
        // a non-default, non-empty description so the alert is actionable.
        let cases: [GPXRouteParserError] = [
            .invalidDocument,
            .noRoutePoints,
            .fileTooLarge,
            .tooManyElements
        ]

        for error in cases {
            let description = error.errorDescription ?? ""
            #expect(!description.isEmpty)
            #expect(!description.contains("couldn’t be completed"))
            #expect(!description.contains("error 0."))
            #expect(error.localizedDescription == description)
        }
    }

    @Test(arguments: ["A", "\u{0301}"])
    func boundsHostileRouteNameLength(repeated: String) throws {
        // A GPX file is an exchange format: the `<name>` element is fully attacker-controlled.
        // Without a bound it is limited only by `maxElementTextCharacters` (1,000,000), and the
        // whole string is persisted to UserDefaults and laid out by Core Text on every visit to
        // the Workouts tab, on every launch, until the route is removed.
        // Half a million combining marks are one `Character`, so counting characters bounds nothing.
        let hostileName = "A" + String(repeating: repeated, count: 499_999)
        let data = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="AIPedometerTests">
          <metadata><name>\(hostileName)</name></metadata>
          <trk><trkseg>
            <trkpt lat="37.33182" lon="-122.03118"><ele>10</ele></trkpt>
            <trkpt lat="37.33282" lon="-122.03218"><ele>25</ele></trkpt>
          </trkseg></trk>
        </gpx>
        """.utf8)

        let route = try GPXRouteParser.parse(
            data: data,
            sourceFilename: "hostile.gpx",
            now: Date(timeIntervalSince1970: 1_000),
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000FF")!
        )

        // Assert a LITERAL bound, never `maxRouteNameCharacters`. Comparing the result against the
        // same constant that produced it is satisfied by any value of that constant, so raising the
        // cap back to 1,000,000 would still pass — the test would prove nothing.
        #expect(route.name.unicodeScalars.count == 200, "A hostile <name> must be cut to the documented 200")
        #expect(hostileName.unicodeScalars.starts(with: route.name.unicodeScalars))
    }

    @Test("antipodal coordinates produce finite distance and duration without NaN")
    func antipodalPointsProduceFiniteDistance() throws {
        let data = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1">
          <trk><trkseg>
            <trkpt lat="0" lon="0"><ele>0</ele></trkpt>
            <trkpt lat="0" lon="180"><ele>0</ele></trkpt>
          </trkseg></trk>
        </gpx>
        """.utf8)

        let route = try GPXRouteParser.parse(data: data, sourceFilename: "antipodal.gpx")
        #expect(route.distanceMeters.isFinite)
        #expect(route.distanceMeters > 20_000_000)
        #expect(route.estimatedDuration.isFinite)
    }

    @Test("empty metadata name falls back to track name")
    func emptyMetadataNameFallsBackToTrackName() throws {
        let data = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1">
          <metadata><name>   </name></metadata>
          <trk>
            <name>Sunset Ridge</name>
            <trkseg>
              <trkpt lat="37.33182" lon="-122.03118"><ele>10</ele></trkpt>
              <trkpt lat="37.33282" lon="-122.03218"><ele>15</ele></trkpt>
            </trkseg>
          </trk>
        </gpx>
        """.utf8)

        let route = try GPXRouteParser.parse(data: data, sourceFilename: "fallback.gpx")
        #expect(route.name == "Sunset Ridge")
    }

    @Test("rejects malformed XML including duplicate attributes, mismatched tags, and invalid UTF-8")
    func rejectsMalformedXML() {
        let malformedSamples: [Data] = [
            Data("<gpx version=\"1.1\" version=\"1.1\"><trk><trkseg><trkpt lat=\"0\" lon=\"0\"/><trkpt lat=\"0\" lon=\"0.001\"/></trkseg></trk></gpx>".utf8),
            Data("<gpx><trk><trkseg><trkpt lat=\"0\" lon=\"0\"/></trk></trkseg></gpx>".utf8),
            Data("<gpx><trk><trkseg><trkpt lat=\"0\" lon=\"0\"".utf8),
            Data([0x3C, 0x67, 0x70, 0x78, 0x3E, 0xFF, 0xFE, 0x3C, 0x2F, 0x67, 0x70, 0x78, 0x3E])
        ]
        for sample in malformedSamples {
            #expect(throws: GPXRouteParserError.invalidDocument) {
                _ = try GPXRouteParser.parse(data: sample, sourceFilename: "bad.gpx")
            }
        }
    }

    @Test("aborts deeply nested XML exceeding maxElementDepth")
    func rejectsExcessiveNestingDepth() {
        let depth = GPXRouteParser.maxElementDepth + 5
        let opening = String(repeating: "<n>", count: depth)
        let closing = String(repeating: "</n>", count: depth)
        let data = Data("""
        <?xml version="1.0"?>
        <gpx version="1.1">
          <metadata>\(opening)deep\(closing)</metadata>
          <trk><trkseg>
            <trkpt lat="37.33182" lon="-122.03118"/><trkpt lat="37.33282" lon="-122.03218"/>
          </trkseg></trk>
        </gpx>
        """.utf8)

        #expect(throws: GPXRouteParserError.tooManyElements) {
            _ = try GPXRouteParser.parse(data: data, sourceFilename: "deep.gpx")
        }
    }

    @Test("rejects GPX documents containing internal DTD entity declarations")
    func rejectsDTDEntityDeclarations() {
        let data = Data("""
        <?xml version="1.0"?>
        <!DOCTYPE gpx [
          <!ENTITY note "custom">
        ]>
        <gpx version="1.1">
          <metadata><name>&note;</name></metadata>
          <trk><trkseg>
            <trkpt lat="37.33182" lon="-122.03118"/><trkpt lat="37.33282" lon="-122.03218"/>
          </trkseg></trk>
        </gpx>
        """.utf8)

        #expect(throws: GPXRouteParserError.invalidDocument) {
            _ = try GPXRouteParser.parse(data: data, sourceFilename: "dtd.gpx")
        }
    }

    private func writeTemporaryGPX(filename: String, contents: String) throws -> URL {
        try writeTemporaryGPX(filename: filename, data: Data(contents.utf8))
    }

    private func writeTemporaryGPX(filename: String, data: Data) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GPXRouteImporterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(filename)
        try data.write(to: url)
        return url
    }
}

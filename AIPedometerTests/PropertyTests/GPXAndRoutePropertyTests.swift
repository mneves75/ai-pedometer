import Foundation
import Testing

@testable import AIPedometer

@Suite("Property: GPX and Routes")
struct GPXAndRoutePropertyTests {
    @Test("Joining disconnected segments adds only the distances and climbs within each segment")
    func disconnectedSegmentMetricsAreAdditive() throws {
        func parse(_ segments: String) throws -> ImportedRoute {
            let xml = "<gpx version=\"1.1\"><trk>\(segments)</trk></gpx>"
            return try GPXRouteParser.parse(data: Data(xml.utf8), sourceFilename: "segments.gpx")
        }

        for seed: UInt64 in 1...24 {
            var rng = SeededGenerator(seed: seed)
            let segments = (0..<rng.nextInt(in: 2...6)).map { index in
                let latitude = rng.nextInt(in: -70...70)
                let elevation = index * 100
                let change = rng.nextInt(in: -50...50)
                return """
                <trkseg>
                  <trkpt lat="\(latitude)" lon="0"><ele>\(elevation)</ele></trkpt>
                  <trkpt lat="\(latitude)" lon="0.01"><ele>\(elevation + change)</ele></trkpt>
                </trkseg>
                """
            }
            let parts = try segments.map(parse)
            let joined = try parse(segments.joined())
            #expect(joined.distanceMeters == parts.reduce(0) { $0 + $1.distanceMeters })
            #expect(joined.elevationGainMeters == parts.reduce(0) { $0 + $1.elevationGainMeters })
            #expect(joined.elevationLossMeters == parts.reduce(0) { $0 + $1.elevationLossMeters })
            #expect(joined.previewSegments.count == segments.count)
        }
    }

    @Test("Per-segment floating-point accumulation preserves exact elevation gain parity across segment joins")
    func multiPointSegmentElevationGainParity() throws {
        let seg1 = "<trkseg><trkpt lat=\"0\" lon=\"0\"><ele>0</ele></trkpt><trkpt lat=\"0\" lon=\"0.01\"><ele>1</ele></trkpt></trkseg>"
        let seg2 = "<trkseg><trkpt lat=\"0\" lon=\"0.02\"><ele>0</ele></trkpt><trkpt lat=\"0\" lon=\"0.03\"><ele>0.1</ele></trkpt><trkpt lat=\"0\" lon=\"0.04\"><ele>0.2</ele></trkpt></trkseg>"
        let p1 = try GPXRouteParser.parse(data: Data("<gpx version=\"1.1\"><trk>\(seg1)</trk></gpx>".utf8), sourceFilename: "s1.gpx")
        let p2 = try GPXRouteParser.parse(data: Data("<gpx version=\"1.1\"><trk>\(seg2)</trk></gpx>".utf8), sourceFilename: "s2.gpx")
        let joined = try GPXRouteParser.parse(data: Data("<gpx version=\"1.1\"><trk>\(seg1)\(seg2)</trk></gpx>".utf8), sourceFilename: "joined.gpx")
        #expect(joined.elevationGainMeters == p1.elevationGainMeters + p2.elevationGainMeters)
    }

    @Test("Valid multi-segment GPX inputs produce finite non-negative route metrics and ignore extension tracks")
    func validGeneratedGPXProducesFiniteNonNegativeMetrics() throws {
        for seed: UInt64 in 1...80 {
            var rng = SeededGenerator(seed: seed)
            let pointCount = rng.nextInt(in: 2...25)
            var baseLat = rng.nextDouble(in: -60.0...60.0)
            var baseLon = rng.nextDouble(in: -150.0...150.0)
            let longName = String(repeating: "Trail\(seed) ", count: rng.nextInt(in: 1...40))

            var xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <gpx version="1.1">
              <trk>
                <name>\(longName)</name>
                <extensions><trkpt lat="0.0" lon="0.0"><ele>999</ele></trkpt></extensions>
                <trkseg>
            """

            for index in 0..<pointCount {
                baseLat = min(max(baseLat + rng.nextDouble(in: -0.01...0.01), -89.9), 89.9)
                baseLon = min(max(baseLon + rng.nextDouble(in: -0.01...0.01), -179.9), 179.9)
                let ele: String = if rng.nextBool(probability: 0.15) {
                    "1e308"
                } else {
                    String(format: "%.2f", rng.nextDouble(in: -100.0...4_000.0))
                }
                xml += """
                      <trkpt lat="\(String(format: "%.6f", baseLat))" lon="\(String(format: "%.6f", baseLon))">
                        <ele>\(ele)</ele>
                      </trkpt>
                """
                if index == pointCount / 2 && pointCount >= 4 {
                    xml += "</trkseg><trkseg>"
                }
            }

            xml += """
                </trkseg>
              </trk>
            </gpx>
            """

            let route = try GPXRouteParser.parse(data: Data(xml.utf8), sourceFilename: "seed_\(seed).gpx")
            #expect(route.pointCount == pointCount)
            #expect(route.name.count <= GPXRouteParser.maxRouteNameCharacters)
            #expect(route.distanceMeters.isFinite && route.distanceMeters >= 0)
            #expect(route.elevationGainMeters.isFinite && route.elevationGainMeters >= 0)
            #expect(route.elevationLossMeters.isFinite && route.elevationLossMeters >= 0)
            #expect(route.estimatedDuration.isFinite && route.estimatedDuration >= 0)
        }
    }

    @Test("Truncated or malformed XML inputs throw cleanly without trapping")
    func malformedGPXInputsNeverCrash() {
        for seed: UInt64 in 1...60 {
            var rng = SeededGenerator(seed: seed)
            let alphabet = Array("<gpx><trkpt lat=\"NaN\" lon=\"999\"><ele>-1e309</ele></trkpt></&;>")
            let len = rng.nextInt(in: 0...120)
            let payload = String((0..<len).map { _ in rng.nextElement(from: alphabet) })

            do {
                _ = try GPXRouteParser.parse(data: Data(payload.utf8), sourceFilename: "fuzz_\(seed).gpx")
            } catch is GPXRouteParserError {
                // Expected safe rejection.
            } catch {
                Issue.record("Seed \(seed) threw unexpected error type: \(error)")
            }
        }
    }

    @Test("boundedRouteName caps Unicode scalars including combining-mark floods")
    func boundedRouteNameCapsUnicodeScalars() {
        let combining = String(repeating: "\u{0301}", count: 1_000)
        for seed: UInt64 in 1...30 {
            var rng = SeededGenerator(seed: seed)
            let prefixLen = rng.nextInt(in: 1...250)
            let input = String(repeating: "a", count: prefixLen) + combining + "tail"
            let bounded = GPXRouteParser.boundedRouteName(input)
            #expect(bounded.unicodeScalars.count <= 200)
            #expect(bounded.unicodeScalars.count == min(input.unicodeScalars.count, 200))
            #expect(bounded.unicodeScalars.elementsEqual(input.unicodeScalars.prefix(200)))
        }
    }
}

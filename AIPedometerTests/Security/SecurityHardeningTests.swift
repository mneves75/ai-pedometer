import Foundation
import MapKit
import Testing

@testable import AIPedometer

@Suite("Security Hardening Regression Tests")
struct SecurityHardeningTests {
    @Test("NV1: GPX route at polar latitudes (+/-90) produces a finite MapKit camera rect", arguments: [90.0, -90.0])
    @MainActor
    func polarGPXYieldsFiniteCameraRect(latitude: Double) throws {
        let near = latitude > 0 ? 89.9 : -89.9
        let gpx = """
        <?xml version="1.0"?>
        <gpx version="1.1" creator="SecurityHardeningTests">
          <trk><trkseg>
            <trkpt lat="\(latitude)" lon="0"/>
            <trkpt lat="\(near)" lon="0"/>
          </trkseg></trk>
        </gpx>
        """
        let route = try GPXRouteParser.parse(data: Data(gpx.utf8), sourceFilename: "polar.gpx")
        let coords = route.previewSegments.flatMap { $0 }.map {
            CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
        }
        let rect = try #require(RoutePreview.cameraRect(for: coords))
        #expect(rect.origin.x.isFinite && rect.origin.y.isFinite)
        #expect(rect.size.width.isFinite && rect.size.height.isFinite)
    }

    @Test("NV1: Non-finite coordinates fall back safely to nil camera rect")
    @MainActor
    func nonFiniteCoordinatesReturnNilCameraRect() {
        let bad = [CLLocationCoordinate2D(latitude: .nan, longitude: .infinity)]
        #expect(RoutePreview.cameraRect(for: bad) == nil)
    }

    @Test("H1: WatchSyncService.makeEncodedPayload rotates senderID before encoding and WatchPayloadAcceptanceState accepts recovery")
    @MainActor
    func watchRevisionOverflowRotatesSenderID() throws {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }

        let initialSender = UUID()
        var currentSender = initialSender
        testDefaults.defaults.set(String(UInt64.max), forKey: "watchPayload.revision")

        // Watch already accepted UInt64.max from the initial sender.
        var watchState = WatchPayloadAcceptanceState()
        let beforeOverflow = WatchPayload(
            senderID: initialSender,
            revision: UInt64.max,
            todaySteps: 5_000,
            goalSteps: 10_000,
            goalProgress: 0.5,
            currentStreak: 3,
            lastUpdated: Date(timeIntervalSince1970: 1_800_000_000),
            weeklySteps: [5_000],
            sentAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let acceptedInitial = watchState.accept(beforeOverflow)
        #expect(acceptedInitial)

        // Exercise the exact production payload construction & encoding path.
        let stepData = SharedStepData(
            todaySteps: 5_100,
            goalSteps: 10_000,
            goalProgress: 0.51,
            currentStreak: 3,
            lastUpdated: Date(timeIntervalSince1970: 1_800_000_010),
            weeklySteps: [5_100]
        )
        let encodedRecovery = try WatchSyncService.makeEncodedPayload(
            stepData: stepData,
            now: Date(timeIntervalSince1970: 1_800_000_010),
            userDefaults: testDefaults.defaults,
            currentSenderID: &currentSender
        )
        let recoveryPayload = try #require(WatchPayload.decode(from: encodedRecovery))
        #expect(recoveryPayload.revision == 1)
        #expect(recoveryPayload.senderID == currentSender)
        #expect(recoveryPayload.senderID != initialSender)
        #expect(testDefaults.defaults.string(forKey: "watchPayload.revision") == "1")
        #expect(testDefaults.defaults.string(forKey: "watchPayload.senderID") == currentSender.uuidString)

        let acceptedRecovery = watchState.accept(recoveryPayload)
        #expect(acceptedRecovery)

        // Unparsable stored value also rotates cleanly through the production path.
        let beforeCorrupt = currentSender
        testDefaults.defaults.set("not-a-number", forKey: "watchPayload.revision")
        let encodedCorruptRecovery = try WatchSyncService.makeEncodedPayload(
            stepData: stepData,
            now: Date(timeIntervalSince1970: 1_800_000_020),
            userDefaults: testDefaults.defaults,
            currentSenderID: &currentSender
        )
        let corruptRecovery = try #require(WatchPayload.decode(from: encodedCorruptRecovery))
        #expect(corruptRecovery.revision == 1)
        #expect(corruptRecovery.senderID != beforeCorrupt)
    }

    @Test("H3: ActivitySettings rejects out-of-range and non-finite manual step lengths", arguments: [
        1e308, Double.infinity, Double.nan, -1.0, 0.0, 0.39, 1.21, 5.0
    ])
    func activitySettingsRejectsInvalidStepLengths(raw: Double) {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }
        testDefaults.defaults.set(raw, forKey: AppConstants.UserDefaultsKeys.manualStepLengthMeters)

        let settings = ActivitySettings.current(userDefaults: testDefaults.defaults)
        #expect(settings.manualStepLength == AppConstants.Defaults.manualStepLengthMeters)
        #expect(settings.manualStepLength.isFinite)
        #expect(ActivitySettings.validManualStepLengthRange.contains(settings.manualStepLength))
    }

    @Test("H3: ActivitySettings preserves valid manual step lengths inside slider bounds", arguments: [0.4, 0.78, 1.2])
    func activitySettingsPreservesValidStepLengths(raw: Double) {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }
        testDefaults.defaults.set(raw, forKey: AppConstants.UserDefaultsKeys.manualStepLengthMeters)

        let settings = ActivitySettings.current(userDefaults: testDefaults.defaults)
        #expect(settings.manualStepLength == raw)
    }

    @Test("H4: ImportedRouteStorage drops stored routes with invalid coordinates and bounds sourceFilename")
    func importedRouteStorageRevalidatesAndBoundsOnLoad() throws {
        let testDefaults = TestUserDefaults()
        defer { testDefaults.reset() }

        let poisoned = ImportedRoute(
            id: UUID(),
            name: "Poisoned",
            sourceFilename: "poisoned.gpx",
            importedAt: Date(timeIntervalSince1970: 1_000),
            pointCount: 2,
            waypointCount: 0,
            distanceMeters: 100,
            elevationGainMeters: 0,
            elevationLossMeters: 0,
            estimatedDuration: 100,
            previewPoints: [RouteCoordinate(latitude: 1000, longitude: 0, elevationMeters: nil)]
        )
        let key = "securityTest.importedRoute"
        testDefaults.defaults.set(try JSONEncoder().encode(poisoned), forKey: key)
        #expect(ImportedRouteStorage.load(defaults: testDefaults.defaults, key: key) == nil)
        #expect(testDefaults.defaults.data(forKey: key) == nil)

        let longFilename = ImportedRoute(
            id: UUID(),
            name: "Valid",
            sourceFilename: String(repeating: "f", count: 500) + ".gpx",
            importedAt: Date(timeIntervalSince1970: 1_000),
            pointCount: 2,
            waypointCount: 0,
            distanceMeters: 100,
            elevationGainMeters: 0,
            elevationLossMeters: 0,
            estimatedDuration: 100,
            previewPoints: [
                RouteCoordinate(latitude: 37.0, longitude: -122.0, elevationMeters: 10),
                RouteCoordinate(latitude: 37.001, longitude: -122.001, elevationMeters: 12)
            ]
        )
        testDefaults.defaults.set(try JSONEncoder().encode(longFilename), forKey: key)
        let loaded = try #require(ImportedRouteStorage.load(defaults: testDefaults.defaults, key: key))
        #expect(loaded.sourceFilename.count == 200)
    }

    @Test("SharedStepData clamps extreme decoded counts and bounds weeklySteps to 7 days so sums cannot overflow")
    func sharedStepDataClampsExtremeDecodedCounts() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let hugeWeekly = Array(repeating: String(Int.max), count: 1_001).joined(separator: ",")
        let json = """
        {"schemaVersion":1,"todaySteps":\(Int.max),"goalSteps":-50,"goalProgress":-1.0,"currentStreak":\(Int.max),"lastUpdated":\(now.timeIntervalSinceReferenceDate),"weeklySteps":[\(hugeWeekly)]}
        """
        let decoded = try JSONDecoder().decode(SharedStepData.self, from: Data(json.utf8))
        #expect(decoded.todaySteps <= Int.max / 1_000)
        #expect(decoded.todaySteps >= 0)
        #expect(decoded.goalSteps == 0)
        #expect(decoded.goalProgress == 0)
        #expect(decoded.weeklySteps.count == 7)
        #expect(decoded.weeklySteps.allSatisfy { $0 >= 0 && $0 <= Int.max / 1_000 })
        // Multiplying by 100 and summing weeklySteps must never overflow on 32- or 64-bit Int.
        let (_, mulOverflow) = decoded.todaySteps.multipliedReportingOverflow(by: 100)
        #expect(!mulOverflow)
        let weeklySum = decoded.weeklySteps.reduce(0, +)
        #expect(weeklySum >= 0)
    }

    @Test("GPXRouteParser rejects combining-scalar UTF-8 text expansion exceeding maxElementTextCharacters")
    func gpxRejectsCombiningScalarUTF8Expansion() {
        // U+0301 (combining acute accent) is 2 UTF-8 bytes; 600,000 of them after "a" is 1 grapheme cluster
        // (`String.count == 1`) but 1.2 MB of UTF-8 bytes (> 1_000_000 cap). Comment forces XMLParser path too.
        let payload = "a" + String(repeating: "\u{0301}", count: 600_000)
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!-- force XMLParser fallback -->
        <gpx version="1.1">
          <metadata><name>\(payload)</name></metadata>
          <trk><trkseg>
            <trkpt lat="37.0" lon="-122.0"/><trkpt lat="37.001" lon="-122.001"/>
          </trkseg></trk>
        </gpx>
        """
        #expect(throws: GPXRouteParserError.tooManyElements) {
            _ = try GPXRouteParser.parse(data: Data(xml.utf8), sourceFilename: "combining.gpx")
        }
    }
}

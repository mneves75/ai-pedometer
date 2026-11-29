import Foundation

enum ImportedRouteStorage {
    static func load(
        defaults: UserDefaults = .standard,
        key: String = AppConstants.UserDefaultsKeys.importedGPXRoute
    ) -> ImportedRoute? {
        guard let data = defaults.data(forKey: key),
              let route = try? JSONDecoder().decode(ImportedRoute.self, from: data) else { return nil }
        guard Self.isValid(route) else {
            clear(defaults: defaults, key: key)
            return nil
        }
        // Builds before the name/filename bounds stored them at full length; apply on the way out too.
        let boundedName = GPXRouteParser.boundedRouteName(route.name)
        let boundedFilename = GPXRouteParser.boundedRouteName(route.sourceFilename)
        guard boundedName.count != route.name.count || boundedFilename.count != route.sourceFilename.count else {
            return route
        }
        return ImportedRoute(
            id: route.id,
            name: boundedName,
            sourceFilename: boundedFilename,
            importedAt: route.importedAt,
            pointCount: route.pointCount,
            waypointCount: route.waypointCount,
            distanceMeters: route.distanceMeters,
            elevationGainMeters: route.elevationGainMeters,
            elevationLossMeters: route.elevationLossMeters,
            estimatedDuration: route.estimatedDuration,
            previewPoints: route.previewPoints,
            previewSegmentLengths: route.previewSegmentLengths
        )
    }

    private static func isValid(_ route: ImportedRoute) -> Bool {
        guard route.distanceMeters.isFinite, route.distanceMeters >= 0,
              route.elevationGainMeters.isFinite, route.elevationGainMeters >= 0,
              route.elevationLossMeters.isFinite, route.elevationLossMeters >= 0,
              route.estimatedDuration.isFinite, route.estimatedDuration >= 0 else {
            return false
        }
        for point in route.previewPoints {
            guard point.latitude.isFinite, (-90.0...90.0).contains(point.latitude),
                  point.longitude.isFinite, (-180.0...180.0).contains(point.longitude) else {
                return false
            }
            if let ele = point.elevationMeters, !ele.isFinite {
                return false
            }
        }
        return true
    }

    static func save(
        _ route: ImportedRoute,
        defaults: UserDefaults = .standard,
        key: String = AppConstants.UserDefaultsKeys.importedGPXRoute
    ) throws {
        let data = try JSONEncoder().encode(route)
        defaults.set(data, forKey: key)
    }

    static func clear(
        defaults: UserDefaults = .standard,
        key: String = AppConstants.UserDefaultsKeys.importedGPXRoute
    ) {
        defaults.removeObject(forKey: key)
    }
}

# Tech Stack

Derived from current code and documentation.

## Language and Tooling
- Swift 6.2
- Xcode 26.x or 27.x
- XcodeGen (project.yml), with CI tool versions and checksums in Scripts/install-ci-tools.sh

## UI
- SwiftUI
- SF Symbols
- Liquid Glass (iOS 26+) with fallbacks

## Data and State
- SwiftData for persistence
- Observation framework (@Observable)
- App Group `SharedStepData` snapshots for widgets; WatchConnectivity snapshots for Apple Watch

## AI
- Foundation Models (on-device)

## Health and Motion
- HealthKit
- CoreMotion (CMPedometer)

## Notifications
- UserNotifications

## Watch and Widgets
- watchOS app (WatchConnectivity). The Watch advertises snapshot v1 through its outgoing application context. The phone sends 63 bytes plus four per day when supported, or legacy JSON. Both transports share the same sender and revision ordering.
- WidgetKit (Home Screen + Lock Screen)
- Live Activities

## Store
- StoreKit (tip jar)

## Performance and Metrics
- MetricKit

## Testing
- Swift Testing (AIPedometerTests) with deterministic property tests and trace capture
- EveryState for bounded TLA+ checks and trace conformance
- XCUITest (AIPedometerUITests)
- App Store Connect CLI (`asc`) for release-readiness checks when credentials are configured

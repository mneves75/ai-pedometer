import Foundation

/// What one refresh read, ready to publish as the day's figures.
struct TodayActivity {
    enum Source {
        case healthKit
        case motion(PedometerSnapshot)
        case unavailable
    }

    var source: Source
    var steps = 0
    var distance = 0.0
    var floors = 0
    var heartRate: HeartRateSample?
    /// `.distantPast` marks figures that could not be read.
    var lastUpdated: Date
    var usesMotionFallback: Bool
}

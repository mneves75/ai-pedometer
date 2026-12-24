import Foundation

/// Step, distance and floor totals: HealthKit's figures waiting for the first pedometer sample, or the
/// offset added to every later one.
struct LiveStepTotals: Equatable, Sendable {
    var steps = 0
    var distance = 0.0
    var floors = 0

    /// What these totals count beyond `sample` (an Apple Watch), so live updates show
    /// max(HealthKit, CMPedometer) without double counting.
    func offset(over sample: PedometerSnapshot) -> LiveStepTotals {
        LiveStepTotals(
            steps: max(steps - sample.steps, 0),
            distance: max(distance - sample.distance, 0),
            floors: max(floors - sample.floorsAscended, 0)
        )
    }
}

/// The live pedometer stream. Only steps mode has one.
enum LivePedometer: Sendable {
    /// No stream. The mode it was last configured for: `.steps` means the start failed, `nil` that it
    /// was never configured.
    case stopped(ActivityTrackingMode?)
    /// Stream requested for `day`, no sample yet. `seed` is a HealthKit total waiting for the first one.
    case starting(day: Date, seed: LiveStepTotals?)
    /// Stream for `day`, with its last sample and the offset added to every sample.
    case running(day: Date, offset: LiveStepTotals, sample: PedometerSnapshot)

    var mode: ActivityTrackingMode? {
        if case let .stopped(mode) = self { return mode }
        return .steps
    }

    var day: Date? {
        switch self {
        case .stopped: nil
        case let .starting(day, _), let .running(day, _, _): day
        }
    }

    /// Whether the stream holds totals from HealthKit or Motion.
    var hasBaseline: Bool {
        switch self {
        case .stopped: false
        case let .starting(_, seed): seed != nil
        case .running: true
        }
    }

    /// Takes a sample from the current stream and returns the totals to show.
    mutating func receive(_ sample: PedometerSnapshot) -> LiveStepTotals {
        let offset: LiveStepTotals
        switch self {
        case .stopped:
            offset = LiveStepTotals()
        case let .starting(day, seed):
            offset = seed?.offset(over: sample) ?? LiveStepTotals()
            self = .running(day: day, offset: offset, sample: sample)
        case let .running(day, current, _):
            offset = current
            self = .running(day: day, offset: offset, sample: sample)
        }
        return LiveStepTotals(
            steps: sample.steps + offset.steps,
            distance: sample.distance + offset.distance,
            floors: sample.floorsAscended + offset.floors
        )
    }

    /// HealthKit's totals for the stream's day: offset against the last sample, or wait for the first.
    mutating func seed(_ totals: LiveStepTotals) {
        switch self {
        case .stopped:
            break
        case let .starting(day, _):
            self = .starting(day: day, seed: totals)
        case let .running(day, _, sample):
            self = .running(day: day, offset: totals.offset(over: sample), sample: sample)
        }
    }

    /// A Motion query covers the stream's whole day, so it becomes the last sample with no offset.
    mutating func adopt(_ sample: PedometerSnapshot) {
        guard let day else { return }
        self = .running(day: day, offset: LiveStepTotals(), sample: sample)
    }

    /// Keeps the stream and forgets totals that no longer describe what is on screen.
    mutating func dropBaseline() {
        guard let day else { return }
        self = .starting(day: day, seed: nil)
    }
}

import Foundation

extension WorkoutSession {
    /// Records how one HealthKit export attempt ended. A cancelled attempt is not a failure: the row stays
    /// pending and its failure metadata, which orders the pending batch, is left alone.
    func applyHealthKitExport(_ result: Result<HealthKitWorkoutSaveOutcome, any Error>, at date: Date) {
        switch result {
        case .success(.exported(let workoutID)):
            healthKitWorkoutID = workoutID
            healthKitExportState = .exported
            clearHealthKitExportFailure()
        case .success(.deferred):
            healthKitExportState = .pending
        case .success(.notRequired):
            healthKitExportState = .notRequired
            clearHealthKitExportFailure()
        case .failure(let error):
            healthKitExportState = .pending
            guard !(error is CancellationError) else { return }
            healthKitExportFailureCount += 1
            healthKitExportLastFailureAt = date
            let nsError = error as NSError
            healthKitExportLastErrorCode = "\(nsError.domain):\(nsError.code)"
        }
    }

    private func clearHealthKitExportFailure() {
        healthKitExportFailureCount = 0
        healthKitExportLastFailureAt = nil
        healthKitExportLastErrorCode = nil
    }
}

/// The fields finishing or discarding a workout changes, so a failed save can put them back.
struct WorkoutSessionCheckpoint {
    private let endTime: Date?
    private let updatedAt: Date
    private let deletedAt: Date?
    private let steps: Int
    private let distance: Double
    private let activeCalories: Double
    private let exportStateRaw: String?
    private let exportIdentifier: UUID?
    private let failureCount: Int?
    private let failureAt: Date?
    private let errorCode: String?

    @MainActor
    init(_ session: WorkoutSession) {
        endTime = session.endTime
        updatedAt = session.updatedAt
        deletedAt = session.deletedAt
        steps = session.steps
        distance = session.distance
        activeCalories = session.activeCalories
        exportStateRaw = session.healthKitExportStateRaw
        exportIdentifier = session.healthKitExportIdentifier
        failureCount = session.healthKitExportFailureCountValue
        failureAt = session.healthKitExportLastFailureAt
        errorCode = session.healthKitExportLastErrorCode
    }

    @MainActor
    func restore(_ session: WorkoutSession) {
        session.endTime = endTime
        session.updatedAt = updatedAt
        session.deletedAt = deletedAt
        session.steps = steps
        session.distance = distance
        session.activeCalories = activeCalories
        session.healthKitExportStateRaw = exportStateRaw
        session.healthKitExportIdentifier = exportIdentifier
        session.healthKitExportFailureCountValue = failureCount
        session.healthKitExportLastFailureAt = failureAt
        session.healthKitExportLastErrorCode = errorCode
    }
}

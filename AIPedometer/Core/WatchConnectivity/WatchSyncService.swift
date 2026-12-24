#if canImport(WatchConnectivity)
import Foundation
import WatchConnectivity

@MainActor
final class WatchSyncService: NSObject, WCSessionDelegate {
    static let shared = WatchSyncService()

    private enum RevisionStorageKey {
        static let senderID = "watchPayload.senderID"
        static let revision = "watchPayload.revision"
    }

    private static let durableQueueMinInterval: TimeInterval = 10 * 60
    /// How long an unchanged step count waits before the same snapshot is delivered again.
    private static let unchangedStepsInterval: TimeInterval = 45 * 60
    private static let payloadEncoder = JSONEncoder()
    private let userDefaults: UserDefaults
    private var senderID: UUID
    private var lastQueuedTransferAt: Date?
    private var lastReachableSendAt: Date?
    private var lastReachableSentData: SharedStepData?
    private var lastContextUpdateAt: Date?
    private var lastContextSentData: SharedStepData?
    private var lastQueuedTransferMode: ActivityTrackingMode?
    private var reachableSendGeneration: UInt64 = 0
    /// The latest snapshot offered before `WCSession` finished activating. `isPaired` and
    /// `isWatchAppInstalled` are undefined until then, so it is held and sent on `.activated`.
    private var pendingStepData: SharedStepData?

    private override init() {
        let userDefaults = UserDefaults.standard
        self.userDefaults = userDefaults
        if let storedSenderID = userDefaults.string(forKey: RevisionStorageKey.senderID),
           let senderID = UUID(uuidString: storedSenderID) {
            self.senderID = senderID
        } else {
            let senderID = UUID()
            self.senderID = senderID
            userDefaults.set(senderID.uuidString, forKey: RevisionStorageKey.senderID)
            userDefaults.removeObject(forKey: RevisionStorageKey.revision)
        }
        super.init()
    }

    func start() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func send(stepData: SharedStepData) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else {
            pendingStepData = stepData
            return
        }
        pendingStepData = nil
        guard session.isPaired, session.isWatchAppInstalled else { return }
        let now = Date.now
        do {
            // This is the only throttle for the watch, and it records a channel only once the send happened.
            // The context is a latest-wins snapshot; without a throttle every CMPedometer tick (several per
            // second during a brisk walk) paid a JSON encode + plist serialization + XPC hop to the
            // WatchConnectivity daemon.
            let shouldUpdateContext = Self.shouldSendReachableMessage(
                lastSentAt: lastContextUpdateAt,
                lastSentData: lastContextSentData,
                newData: stepData,
                now: now
            )

            // If reachable, push the snapshot immediately for best UX — but throttle to avoid
            // saturating the WC channel. See implementation-notes.html#finding-watch-connectivity-throttle.
            let shouldSendMessage = session.isReachable && Self.shouldSendReachableMessage(
                lastSentAt: lastReachableSendAt,
                lastSentData: lastReachableSentData,
                newData: stepData,
                now: now
            )

            // Nothing due: skip the encode entirely (hot pedometer tick path). The durable queue below is
            // a fallback for a due snapshot that neither channel took, never a reason to send on its own.
            guard shouldUpdateContext || shouldSendMessage else { return }

            // Queue userInfo as a durability mechanism, but throttle to avoid an unbounded queue.
            let shouldQueueTransfer = Self.shouldQueueDurableTransfer(
                lastQueuedAt: lastQueuedTransferAt,
                lastQueuedMode: lastQueuedTransferMode,
                activityMode: stepData.activityMode,
                now: now
            )

            let encoded = try Self.makeEncodedPayload(
                stepData: stepData,
                now: now,
                userDefaults: userDefaults,
                currentSenderID: &senderID,
                watchContext: session.receivedApplicationContext
            )
            Signposts.sync.event("WatchPayloadEncoded")
            var contextUpdateSucceeded = false
            if shouldUpdateContext {
                do {
                    try session.updateApplicationContext([WatchPayload.transferKey: encoded])
                    lastContextUpdateAt = now
                    lastContextSentData = stepData
                    contextUpdateSucceeded = true
                    Signposts.sync.event("WatchContextUpdated")
                } catch {
                    Loggers.sync.warning("watch.update_application_context_failed", metadata: [
                        "error": error.localizedDescription
                    ])
                }
            }

            if shouldSendMessage {
                reachableSendGeneration &+= 1
                let sendGeneration = reachableSendGeneration
                let mode = stepData.activityMode
                let allowDurableFallback = !contextUpdateSucceeded
                let fallbackHandler: (@Sendable () -> Void)? = { @Sendable [weak self] in
                    _ = Task { @MainActor [weak self] in
                        self?.handleSendMessageFailure(
                            encoded: encoded,
                            activityMode: mode,
                            allowDurableFallback: allowDurableFallback,
                            sendGeneration: sendGeneration
                        )
                    }
                }

                // The errorHandler MUST come from the `nonisolated` helper below. `send` runs on
                // `@MainActor`, and `WCSession`'s errorHandler block is NOT `@Sendable`
                // (WCSession.h), so an inline closure would inherit MainActor isolation — and the
                // WatchConnectivity daemon invokes the errorHandler on its own background queue,
                // which would trip `swift_task_isCurrentExecutor` (EXC_BREAKPOINT) on a failed
                // send. Same crash class as `MotionService.query`.
                session.sendMessage(
                    [WatchPayload.transferKey: encoded],
                    replyHandler: nil,
                    errorHandler: Self.makeSendMessageErrorHandler(onFailure: fallbackHandler)
                )
                lastReachableSendAt = now
                lastReachableSentData = stepData
                Signposts.sync.event("WatchMessageSent")
            }

            if Self.shouldSendDurableUserInfoTransfer(
                shouldQueueTransfer: shouldQueueTransfer,
                contextUpdateSucceeded: contextUpdateSucceeded,
                sentReachableMessage: shouldSendMessage
            ) {
                session.transferUserInfo([WatchPayload.transferKey: encoded])
                lastQueuedTransferAt = now
                lastQueuedTransferMode = stepData.activityMode
                Signposts.sync.event("WatchTransferQueued")
            }
        } catch {
            Loggers.sync.error("watch.payload_encode_failed", metadata: [
                "error": error.localizedDescription
            ])
        }
    }

    /// Builds and encodes the next `WatchPayload`, advancing the persisted revision and rotating
    /// `currentSenderID` *before* constructing the payload so recovery revision `1` always carries
    /// the newly rotated sender identity.
    static func makeEncodedPayload(
        stepData: SharedStepData,
        now: Date,
        userDefaults: UserDefaults,
        currentSenderID: inout UUID,
        watchContext: [String: Any] = [:]
    ) throws -> Data {
        let revision = advanceRevision(userDefaults: userDefaults, currentSenderID: &currentSenderID)
        let payload = WatchPayload(
            senderID: currentSenderID,
            revision: revision,
            todaySteps: stepData.todaySteps,
            goalSteps: stepData.goalSteps,
            goalProgress: stepData.goalProgress,
            currentStreak: stepData.currentStreak,
            lastUpdated: stepData.lastUpdated,
            weeklySteps: stepData.weeklySteps,
            sentAt: now,
            activityMode: stepData.activityMode
        )
        return try payload.encoded(for: watchContext, encoder: payloadEncoder)
    }

    /// `transferUserInfo` is only needed as a durability fallback when neither
    /// `updateApplicationContext` nor `sendMessage` delivered the snapshot.
    static func shouldSendDurableUserInfoTransfer(
        shouldQueueTransfer: Bool,
        contextUpdateSucceeded: Bool,
        sentReachableMessage: Bool
    ) -> Bool {
        shouldQueueTransfer && !contextUpdateSucceeded && !sentReachableMessage
    }

    static func shouldQueueDurableTransfer(
        lastQueuedAt: Date?,
        lastQueuedMode: ActivityTrackingMode?,
        activityMode: ActivityTrackingMode,
        now: Date,
        minInterval: TimeInterval = durableQueueMinInterval
    ) -> Bool {
        guard let lastQueuedAt else { return true }
        guard lastQueuedMode == activityMode else { return true }
        return now.timeIntervalSince(lastQueuedAt) >= minInterval
    }

    static func shouldHandleSendMessageFailure(
        failedGeneration: UInt64,
        latestGeneration: UInt64
    ) -> Bool {
        failedGeneration == latestGeneration
    }

    /// Advances the persisted watch payload revision without trapping on `UInt64.max` or corrupted
    /// storage: on overflow or an unparsable value, rotates `senderID` and restarts at revision `1`.
    static func advanceRevision(userDefaults: UserDefaults, currentSenderID: inout UUID) -> UInt64 {
        let raw = userDefaults.string(forKey: RevisionStorageKey.revision)
        if let raw {
            if let current = UInt64(raw) {
                let (next, overflow) = current.addingReportingOverflow(1)
                if !overflow {
                    userDefaults.set(String(next), forKey: RevisionStorageKey.revision)
                    return next
                }
            }
            let rotated = UUID()
            currentSenderID = rotated
            userDefaults.set(rotated.uuidString, forKey: RevisionStorageKey.senderID)
            userDefaults.set("1", forKey: RevisionStorageKey.revision)
            return 1
        }
        userDefaults.set("1", forKey: RevisionStorageKey.revision)
        return 1
    }

    /// Metadata and day changes must reach a stationary user's watch without a later pedometer tick.
    /// Ordinary ticks wait 5 seconds or 10 steps; an unchanged count waits much longer. Shared by the
    /// reachable-message and application-context channels.
    static func shouldSendReachableMessage(
        lastSentAt: Date?,
        lastSentData: SharedStepData?,
        newData: SharedStepData,
        now: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> Bool {
        SharedStepDataWritePolicy.shouldPersistImmediately(
            previous: lastSentData,
            next: newData,
            lastPersistedAt: lastSentAt,
            now: now,
            maximumStaleness: newData.todaySteps == lastSentData?.todaySteps ? unchangedStepsInterval : 5,
            milestoneDelta: 10,
            calendar: calendar
        )
    }

    /// Builds the `WCSession.sendMessage` errorHandler as a `@Sendable` (nonisolated) closure.
    /// WatchConnectivity invokes it on a background queue and the SDK block is not `@Sendable`,
    /// so it must not inherit this class's `@MainActor` isolation. `AppLogger` is `Sendable` with
    /// `nonisolated` methods, so logging from the background queue is safe.
    nonisolated static func makeSendMessageErrorHandler(
        onFailure: (@Sendable () -> Void)? = nil
    ) -> @Sendable (any Error) -> Void {
        { error in
            Loggers.sync.warning("watch.send_message_failed", metadata: [
                "error": error.localizedDescription
            ])
            onFailure?()
        }
    }

    private func handleSendMessageFailure(
        encoded: Data,
        activityMode: ActivityTrackingMode,
        allowDurableFallback: Bool,
        sendGeneration: UInt64
    ) {
        guard Self.shouldHandleSendMessageFailure(
            failedGeneration: sendGeneration,
            latestGeneration: reachableSendGeneration
        ) else {
            return
        }
        lastReachableSendAt = nil
        lastReachableSentData = nil
        guard allowDurableFallback else { return }
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else {
            return
        }
        let now = Date.now
        guard Self.shouldQueueDurableTransfer(
            lastQueuedAt: lastQueuedTransferAt,
            lastQueuedMode: lastQueuedTransferMode,
            activityMode: activityMode,
            now: now
        ) else {
            return
        }
        session.transferUserInfo([WatchPayload.transferKey: encoded])
        lastQueuedTransferAt = now
        lastQueuedTransferMode = activityMode
        Signposts.sync.event("WatchTransferQueued")
    }

    private func resetReachableThrottle() {
        reachableSendGeneration &+= 1
        lastReachableSendAt = nil
        lastReachableSentData = nil
        lastContextUpdateAt = nil
        lastContextSentData = nil
    }

    private func flushPendingStepData() {
        guard let pendingStepData else { return }
        send(stepData: pendingStepData)
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        if let error {
            Loggers.sync.warning("watch.session_activation_failed", metadata: [
                "error": error.localizedDescription
            ])
        }
        guard activationState == .activated else { return }
        Task { @MainActor in
            self.flushPendingStepData()
        }
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        Task { @MainActor in
            self.resetReachableThrottle()
        }
    }
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor in
            self.resetReachableThrottle()
        }
        session.activate()
    }
}
#endif

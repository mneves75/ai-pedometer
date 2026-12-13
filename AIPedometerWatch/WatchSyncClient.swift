import Foundation
import Observation

#if canImport(WatchConnectivity)
import WatchConnectivity
#endif

#if canImport(WatchConnectivity)
@Observable
@MainActor
final class WatchSyncClient: NSObject, WCSessionDelegate {
    private(set) var payload: WatchPayload = .placeholder
    @ObservationIgnored private var acceptanceState = WatchPayloadAcceptanceState()

    override init() {
        super.init()
        if LaunchConfiguration.shouldUseWatchDemoPayload() {
            payload = WatchPayload(
                todaySteps: 7_842,
                goalSteps: 10_000,
                goalProgress: 0.7842,
                currentStreak: 5,
                lastUpdated: .now,
                weeklySteps: [8_120, 6_530, 10_240, 9_310, 5_870, 11_020, 7_842]
            )
            return
        }
        if WCSession.isSupported() {
            let session = WCSession.default
            session.delegate = self
            session.activate()
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        guard activationState == .activated else { return }
        // `didReceiveApplicationContext` only fires for contexts that arrive while the app runs. The last one
        // the phone sent is kept in `receivedApplicationContext`, so a relaunched watch app shows it instead
        // of the placeholder until the phone happens to send again. The acceptance state still rejects it if
        // a newer payload has already landed.
        handlePayload(from: session.receivedApplicationContext)
        // The outgoing context persists independently of the phone's latest snapshot.
        if !WatchPayload.supportsCompact(session.applicationContext) {
            do {
                try session.updateApplicationContext(WatchPayload.capabilities)
            } catch {
                Loggers.sync.warning("watch.capability_advertisement_failed")
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        handlePayload(from: userInfo)
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        handlePayload(from: applicationContext)
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        handlePayload(from: message)
    }

    private nonisolated func handlePayload(from dictionary: [String: Any]) {
        guard let data = dictionary[WatchPayload.transferKey] as? Data,
              let decoded = WatchPayload.decode(from: data) else { return }
        Task { @MainActor in
            guard acceptanceState.accept(decoded) else {
                Loggers.sync.info("watch.payload_stale_ignored")
                return
            }
            payload = decoded
            Loggers.sync.info("watch.payload_received")
        }
    }
}
#else
@Observable
@MainActor
final class WatchSyncClient: NSObject {
    private(set) var payload: WatchPayload = .placeholder
}
#endif

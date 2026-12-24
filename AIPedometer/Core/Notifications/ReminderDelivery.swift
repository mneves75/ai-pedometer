import Foundation
import FoundationModels
import UserNotifications

/// A notification that repeats every day at `hour`, as this app stores it in iOS.
struct Reminder: Equatable, Sendable {
    let id: String
    let hour: Int
    var text: ReminderText
    /// When the on-device model wrote `text`. Nil for the app's own wording.
    var writtenOn: Date?
}

@Generable
struct ReminderText: Equatable, Sendable {
    @Guide(description: "Notification title of two to four words")
    let title: String

    @Guide(description: "One sentence under 100 characters")
    let body: String

    /// Nil when the model's words do not fit a notification.
    var usable: ReminderText? {
        guard let title = title.modelText(upTo: 30), let body = body.modelText(upTo: 100) else { return nil }
        return ReminderText(title: title, body: body)
    }
}

/// What `ReminderService` needs from iOS. A protocol because permission and pending notifications belong to the
/// system and cannot be set up in a test.
protocol ReminderDelivery: Sendable {
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization() async throws
    func pending() async -> [Reminder]
    /// Replaces a pending reminder with the same id.
    func schedule(_ reminder: Reminder) async throws
    func remove(_ ids: [String]) async
}

/// Every call here waits for a reply from another process, and `removePendingNotificationRequests` waits
/// synchronously. On the main actor a slow reply froze Settings, so each method runs off it.
struct SystemReminderDelivery: ReminderDelivery {
    private static let writtenOnKey = "writtenOn"

    @concurrent
    func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    @concurrent
    func requestAuthorization() async throws {
        _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
    }

    @concurrent
    func pending() async -> [Reminder] {
        await UNUserNotificationCenter.current().pendingNotificationRequests().compactMap { request in
            guard let hour = (request.trigger as? UNCalendarNotificationTrigger)?.dateComponents.hour else { return nil }
            return Reminder(
                id: request.identifier,
                hour: hour,
                text: ReminderText(title: request.content.title, body: request.content.body),
                writtenOn: request.content.userInfo[Self.writtenOnKey] as? Date
            )
        }
    }

    @concurrent
    func schedule(_ reminder: Reminder) async throws {
        let content = UNMutableNotificationContent()
        content.title = reminder.text.title
        content.body = reminder.text.body
        content.sound = .default
        if let writtenOn = reminder.writtenOn {
            content.userInfo = [Self.writtenOnKey: writtenOn]
        }
        try await UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: reminder.id,
            content: content,
            trigger: UNCalendarNotificationTrigger(
                dateMatching: DateComponents(hour: reminder.hour, minute: 0),
                repeats: true
            )
        ))
    }

    @concurrent
    func remove(_ ids: [String]) async {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }
}

extension UNAuthorizationStatus {
    /// Whether the system delivers this app's notifications. `.notDetermined` does not: nothing has
    /// been granted yet.
    var allowsDelivery: Bool {
        switch self {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied, .notDetermined:
            return false
        @unknown default:
            return false
        }
    }
}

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
    @Guide(description: "Notification title, under 30 characters, no digits")
    let title: String

    @Guide(description: "One encouraging sentence, under 100 characters, no digits")
    let body: String

    /// The model's words without stray spaces, or nil when they do not fit a notification. The text repeats until it
    /// is written again, so a number in it would soon be wrong.
    var usable: ReminderText? {
        let text = ReminderText(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            body: body.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        let fits = (1..<30).contains(text.title.count) && (1..<100).contains(text.body.count)
        return fits && !(text.title + text.body).contains { $0.isNumber || $0.isNewline } ? text : nil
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

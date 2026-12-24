import Foundation
import Observation

/// Why a reminder the user turned on cannot be delivered right now.
enum ReminderProblem: Equatable {
    case permissionNotRequested
    case permissionDenied
    case schedulingFailed
}

/// Makes the notifications waiting in iOS match the two reminders the user turned on.
///
/// Only the user changes those preferences. Anything else (permission withdrawn, Apple Intelligence off, the app
/// closed halfway) changes what can be delivered now, and the next `reconcile` puts it right.
@MainActor
@Observable
final class ReminderService {
    static let dailyGoalID = "daily_goal_reminder"
    static let smartID = "ai-motivational-9-0"

    private(set) var problem: ReminderProblem?

    @ObservationIgnored private let delivery: any ReminderDelivery
    @ObservationIgnored private let ai: any FoundationModelsServiceProtocol
    @ObservationIgnored private let health: any HealthKitServiceProtocol
    @ObservationIgnored private let goals: any GoalServiceProtocol
    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private let now: @MainActor () -> Date

    /// The latest run. Each run waits for the one before it, so only one at a time talks to iOS.
    @ObservationIgnored private var latestRun: Task<Void, Never>?
    /// Survives a run that is replaced before it could ask.
    @ObservationIgnored private var mayAskForPermission = false
    @ObservationIgnored private var askedModelOn: Date?

    init(
        delivery: any ReminderDelivery = SystemReminderDelivery(),
        ai: any FoundationModelsServiceProtocol,
        health: any HealthKitServiceProtocol,
        goals: any GoalServiceProtocol,
        userDefaults: UserDefaults = .standard,
        now: @escaping @MainActor () -> Date = { .now }
    ) {
        self.delivery = delivery
        self.ai = ai
        self.health = health
        self.goals = goals
        self.userDefaults = userDefaults
        self.now = now
    }

    /// - Parameter mayAsk: Allows the iOS permission prompt. Pass true only for something the user just did.
    func reconcile(mayAsk: Bool = false) async {
        mayAskForPermission = mayAskForPermission || mayAsk
        let previousRun = latestRun
        previousRun?.cancel()
        let run = Task {
            await previousRun?.value
            guard !Task.isCancelled else { return }
            await matchPreferences()
        }
        latestRun = run
        await run.value
    }

    private var wanted: Set<String> {
        var ids: Set<String> = []
        if userDefaults.bool(forKey: AppConstants.UserDefaultsKeys.notificationsEnabled) { ids.insert(Self.dailyGoalID) }
        if userDefaults.bool(forKey: AppConstants.UserDefaultsKeys.smartRemindersEnabled) { ids.insert(Self.smartID) }
        return ids
    }

    private func matchPreferences() async {
        let wanted = wanted
        let unwanted = Set([Self.dailyGoalID, Self.smartID]).subtracting(wanted)
        if !unwanted.isEmpty { await delivery.remove(unwanted.sorted()) }
        guard !wanted.isEmpty else {
            problem = nil
            mayAskForPermission = false
            return
        }
        guard await hasPermission() else { return }

        let pending = await delivery.pending()
        do {
            // The daily text never changes by itself, so this also refreshes it after a language change.
            if wanted.contains(Self.dailyGoalID), !pending.contains(Self.dailyGoal) {
                try await delivery.schedule(Self.dailyGoal)
            }
            if wanted.contains(Self.smartID), !pending.contains(where: { $0.id == Self.smartID }) {
                try await delivery.schedule(Self.smart)
            }
            problem = nil
        } catch {
            problem = .schedulingFailed
            Loggers.app.error("notifications.schedule_failed", metadata: ["error": error.localizedDescription])
            return
        }
        if wanted.contains(Self.smartID) {
            await personalizeSmartReminder(writtenOn: pending.first { $0.id == Self.smartID }?.writtenOn)
        }
    }

    private func hasPermission() async -> Bool {
        var status = await delivery.authorizationStatus()
        if status == .notDetermined, mayAskForPermission {
            do {
                try await delivery.requestAuthorization()
            } catch {
                Loggers.app.error("notifications.permission_failed", metadata: ["error": error.localizedDescription])
            }
            status = await delivery.authorizationStatus()
        }
        mayAskForPermission = false
        guard !status.allowsDelivery else { return true }
        problem = status == .notDetermined ? .permissionNotRequested : .permissionDenied
        return false
    }

    /// Once a day, replaces the smart reminder's words with ones about the user's recent days. The reminder is
    /// already scheduled, so a model that is missing, slow or wrong costs nothing but the nicer words.
    private func personalizeSmartReminder(writtenOn: Date?) async {
        let today = now()
        let isToday = { (date: Date?) in date.map { Calendar.current.isDate($0, inSameDayAs: today) } ?? false }
        guard ai.availability.isAvailable, !isToday(writtenOn), !isToday(askedModelOn),
              let recent = try? await RecentActivity.load(from: health, goals: goals, userDefaults: userDefaults, now: today)
        else { return }
        let text = await ai.words(for: recent.mode, Self.prompt(recent)) { (text: ReminderText) in text.usable }
        // A newer run replaced this one, for example because the user turned the reminder off.
        guard !Task.isCancelled else { return }
        askedModelOn = today
        guard let text else { return }
        var reminder = Self.smart
        reminder.text = text
        reminder.writtenOn = today
        do {
            try await delivery.schedule(reminder)
        } catch {
            Loggers.app.error("notifications.schedule_failed", metadata: ["error": error.localizedDescription])
        }
    }

    private static func prompt(_ recent: RecentActivity) -> String {
        let ask = recent.goalDays * 2 >= recent.days.count ? "Encourage them to keep it up." : "Invite them to start small."
        return "Write a morning notification for them. \(recent.prompt) \(ask)"
    }

    private static var dailyGoal: Reminder {
        Reminder(
            id: dailyGoalID,
            hour: AppConstants.Notifications.dailyReminderHour,
            text: ReminderText(
                title: L10n.localized("Daily Goal", comment: "Notification title for daily goal reminder"),
                body: L10n.localized("Keep moving to reach your goal today.", comment: "Notification body for daily goal reminder")
            )
        )
    }

    private static var smart: Reminder {
        Reminder(
            id: smartID,
            hour: AppConstants.Notifications.smartReminderHour,
            text: ReminderText(
                title: L10n.localized("Ready to move?", comment: "Smart reminder notification title, before Apple Intelligence adapts it"),
                body: L10n.localized("A few minutes of activity is an easy way to start the day.", comment: "Smart reminder notification body, before Apple Intelligence adapts it")
            )
        )
    }
}

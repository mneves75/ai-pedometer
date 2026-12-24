import Foundation
import Testing
import UserNotifications

@testable import AIPedometer

/// Replays every way a reminder has gone wrong: permission denied or withdrawn, Apple Intelligence missing, slow or
/// answering badly, scheduling failing, the day changing, and the user changing their mind halfway through.
@Suite("Property: Reminders")
@MainActor
struct ReminderPropertyTests {
    @Test("Pending reminders always end up matching the saved preferences", arguments: UInt64(1)...60)
    func pendingRemindersMatchPreferences(seed: UInt64) async {
        var rng = SeededGenerator(seed: seed)
        let saved = TestUserDefaults()
        defer { saved.reset() }
        let ios = FakeReminderDelivery(seed: seed)
        let ai = MockFoundationModelsService()
        func modelAnswers(_ answer: MockFoundationModelsService.Answer) {
            ai.model = { _ in
                await ios.jitter()
                return answer
            }
        }
        var today = Date(timeIntervalSinceReferenceDate: 800_000_000)
        // Without recent activity there is nothing to write about, so the app's own words stay.
        let hasBeenActive = rng.nextBool(probability: 0.8)
        let health = MockHealthKitService()
        health.dailySummariesToReturn = [
            DailyStepSummary(date: today - 86_400, steps: hasBeenActive ? 6_000 : 0, distance: 0, floors: 0, calories: 0, goal: 8_000)
        ]
        let reminders = ReminderService(
            delivery: ios, ai: ai, health: health, goals: FixedGoal(),
            userDefaults: saved.defaults, now: { today }
        )
        var turnedOn: Set<String> = []
        var turnOns = 0
        var runs: [Task<Void, Never>] = []

        func toggle(_ id: String, key: String) -> Bool {
            let isOn = turnedOn.remove(id) == nil
            if isOn {
                turnedOn.insert(id)
                turnOns += 1
            }
            saved.defaults.set(isOn, forKey: key)
            return isOn
        }

        for _ in 0..<14 {
            var mayAsk = false
            switch rng.nextInt(in: 0...7) {
            case 0: mayAsk = toggle(ReminderService.dailyGoalID, key: AppConstants.UserDefaultsKeys.notificationsEnabled)
            case 1, 2: mayAsk = toggle(ReminderService.smartID, key: AppConstants.UserDefaultsKeys.smartRemindersEnabled)
            case 3: ios.status = rng.nextElement(from: [.authorized, .denied, .notDetermined])
            case 4: ai.availability = rng.nextElement(from: [.available, .unavailable(reason: .modelNotReady)])
            case 5: modelAnswers(rng.nextElement(from: Self.answers))
            case 6: ios.canSchedule.toggle()
            default: today += 86_400
            }
            runs.append(Task { [mayAsk] in await reminders.reconcile(mayAsk: mayAsk) })
            for _ in 0..<rng.nextInt(in: 0...6) { await Task.yield() }
        }
        for run in runs { await run.value }
        await reminders.reconcile()

        // Only the user changes a preference.
        #expect(saved.defaults.bool(forKey: AppConstants.UserDefaultsKeys.notificationsEnabled) == turnedOn.contains(ReminderService.dailyGoalID))
        #expect(saved.defaults.bool(forKey: AppConstants.UserDefaultsKeys.smartRemindersEnabled) == turnedOn.contains(ReminderService.smartID))
        #expect(ios.prompts <= turnOns)
        // Nothing the user turned off stays pending, whatever failed on the way.
        #expect(ios.pendingIDs.isSubset(of: turnedOn))
        #expect(ios.writers == 1)
        for reminder in ios.reminders.values where reminder.writtenOn != nil {
            #expect(reminder.text == Self.goodAnswer)
        }

        // Once iOS allows it, everything turned on is pending, and the reason it was not is gone.
        ios.status = .authorized
        ios.canSchedule = true
        await reminders.reconcile()
        #expect(ios.pendingIDs == turnedOn)
        #expect(reminders.problem == nil)

        // The model gets one try a day, and by the next day a working model has written the words.
        let calls = ai.prompts.count
        await reminders.reconcile()
        #expect(ai.prompts.count == calls)
        today += 86_400
        ai.availability = .available
        modelAnswers(.success(Self.goodAnswer))
        await reminders.reconcile()
        let isPersonal = ios.reminders[ReminderService.smartID]?.writtenOn == today
        #expect(isPersonal == (hasBeenActive && turnedOn.contains(ReminderService.smartID)))
        let callsToday = ai.prompts.count
        await reminders.reconcile()
        #expect(ai.prompts.count == callsToday)

        // Withdrawing permission reports the problem and keeps the preference.
        ios.status = .denied
        await reminders.reconcile(mayAsk: true)
        #expect(reminders.problem == (turnedOn.isEmpty ? nil : .permissionDenied))
    }

    @Test("The app's own words follow a language change")
    func ownWordsFollowTheLanguage() async throws {
        let saved = TestUserDefaults()
        defer { saved.reset() }
        saved.defaults.set(true, forKey: AppConstants.UserDefaultsKeys.smartRemindersEnabled)
        let ios = FakeReminderDelivery(seed: 1)
        ios.status = .authorized
        let ai = MockFoundationModelsService()
        ai.availability = .unavailable(reason: .modelNotReady)
        let reminders = ReminderService(
            delivery: ios, ai: ai, health: MockHealthKitService(), goals: FixedGoal(), userDefaults: saved.defaults
        )
        await reminders.reconcile()
        let current = try #require(ios.reminders[ReminderService.smartID])

        var previousLanguage = current
        previousLanguage.text = ReminderText(title: "Bereit?", body: "Ein paar Minuten reichen.")
        try await ios.schedule(previousLanguage)
        await reminders.reconcile()

        #expect(ios.reminders[ReminderService.smartID] == current)
    }

    private static let goodAnswer = ReminderText(title: "Time to stretch your legs", body: "You have found a good rhythm lately. Keep it going!")
    private static let answers: [MockFoundationModelsService.Answer] = [
        .success(goodAnswer),
        .success(ReminderText(title: "  \(goodAnswer.title) ", body: "\n\(goodAnswer.body)")),
        .success(ReminderText(title: "Day 5 of 7", body: goodAnswer.body)),
        .success(ReminderText(title: goodAnswer.title, body: String(repeating: "Keep going. ", count: 9))),
        .success(ReminderText(title: "   ", body: goodAnswer.body)),
        .failure(.guardrailViolation),
        .failure(.generationFailed(underlying: "busy")),
    ]
}

/// Stands in for iOS, which owns the permission and the pending notifications. Every call pauses for a random number
/// of turns, so overlapping runs interleave differently for each seed.
@MainActor
private final class FakeReminderDelivery: ReminderDelivery {
    var status: UNAuthorizationStatus = .notDetermined
    var canSchedule = true
    private(set) var reminders: [String: Reminder] = [:]
    private(set) var prompts = 0
    /// The most calls that were ever running at the same time.
    private(set) var writers = 0
    private var running = 0
    private var rng: SeededGenerator

    init(seed: UInt64) {
        rng = SeededGenerator(seed: seed &+ 1_000)
    }

    var pendingIDs: Set<String> { Set(reminders.keys) }

    func jitter() async {
        for _ in 0..<rng.nextInt(in: 0...4) { await Task.yield() }
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await jitter()
        return status
    }

    func requestAuthorization() async throws {
        prompts += 1
        await jitter()
        status = rng.nextBool() ? .authorized : .denied
    }

    func pending() async -> [Reminder] {
        await call { Array(reminders.values) }
    }

    func schedule(_ reminder: Reminder) async throws {
        try await call {
            guard canSchedule else { throw CocoaError(.userCancelled) }
            reminders[reminder.id] = reminder
        }
    }

    func remove(_ ids: [String]) async {
        await call { ids.forEach { reminders[$0] = nil } }
    }

    private func call<Value>(_ body: () throws -> Value) async rethrows -> Value {
        running += 1
        writers = max(writers, running)
        defer { running -= 1 }
        await jitter()
        return try body()
    }
}

private final class FixedGoal: GoalServiceProtocol {
    let currentGoal = 8_000
    func goal(for date: Date) -> Int? { currentGoal }
    func setGoal(_ value: Int) -> Bool { false }
}

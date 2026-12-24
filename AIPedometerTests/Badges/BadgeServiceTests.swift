import Foundation
import SwiftData
import Testing

@testable import AIPedometer

@Suite("BadgeService")
@MainActor
struct BadgeServiceTests {
    @Test("Unlock persists new badge")
    func unlockPersistsBadge() {
        let persistence = PersistenceController(inMemory: true)
        let service = BadgeService(persistence: persistence)

        let unlocked = service.unlock(.steps5K, metadata: ["steps": "5000"])

        #expect(unlocked == true)
        let earned = service.earnedBadges()
        #expect(earned.count == 1)
        #expect(earned.first?.badgeType == .steps5K)
        #expect(earned.first?.metadata["steps"] == "5000")
        #expect(service.celebratedBadge == .steps5K)
    }

    @Test("Unlock is idempotent")
    func unlockIsIdempotent() {
        let persistence = PersistenceController(inMemory: true)
        let service = BadgeService(persistence: persistence)

        let firstUnlock = service.unlock(.steps10K)
        let secondUnlock = service.unlock(.steps10K)

        #expect(firstUnlock == true)
        #expect(secondUnlock == false)
        let earned = service.earnedBadges().filter { $0.badgeType == .steps10K }
        #expect(earned.count == 1)
    }

    @Test("Failed unlock does not persist a badge on a later save")
    func failedUnlockDoesNotPersistBadgeOnLaterSave() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.mainContext
        let service = BadgeService(
            persistence: persistence,
            saveModelContext: { _ in throw CocoaError(.fileWriteUnknown) }
        )

        #expect(service.unlock(.steps10K) == false)
        #expect(service.celebratedBadge == nil)
        try context.save()

        let badges = try context.fetch(FetchDescriptor<EarnedBadge>())
        #expect(badges.isEmpty)
    }

    @Test("earnedBadges excludes deleted badges")
    func earnedBadgesExcludesDeleted() throws {
        let persistence = PersistenceController(inMemory: true)
        let service = BadgeService(persistence: persistence)
        let context = persistence.container.mainContext

        context.insert(EarnedBadge(badgeType: .steps5K))
        context.insert(EarnedBadge(badgeType: .steps10K, deletedAt: .now))
        try context.save()

        let earned = service.refreshEarnedBadges()
        #expect(earned.count == 1)
        #expect(earned.first?.badgeType == .steps5K)
    }

    @Test("earnedBadgesCache updates after unlock")
    func earnedBadgesCacheUpdatesAfterUnlock() {
        let persistence = PersistenceController(inMemory: true)
        let service = BadgeService(persistence: persistence)

        #expect(service.earnedBadgesCache.isEmpty)

        let unlocked = service.unlock(.steps5K)

        #expect(unlocked == true)
        #expect(service.earnedBadgesCache.contains { $0.badgeType == .steps5K })
    }

    @Test("refreshEarnedBadges deduplicates duplicate badge types")
    func refreshEarnedBadgesDeduplicatesDuplicateBadgeTypes() throws {
        let persistence = PersistenceController(inMemory: true)
        let service = BadgeService(persistence: persistence)
        let context = persistence.container.mainContext
        let older = EarnedBadge(
            badgeType: .steps5K,
            earnedAt: Date(timeIntervalSince1970: 1_000)
        )
        let newer = EarnedBadge(
            badgeType: .steps5K,
            earnedAt: Date(timeIntervalSince1970: 2_000)
        )
        context.insert(older)
        context.insert(newer)
        try context.save()

        let earned = service.refreshEarnedBadges().filter { $0.badgeType == .steps5K }
        #expect(earned.count == 1)
        #expect(earned.first?.earnedAt == newer.earnedAt)
    }

    @Test("A failed badge read neither inserts a duplicate nor sticks as an empty cache")
    func fetchFailureFailsClosedAndRetries() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.mainContext
        context.insert(EarnedBadge(badgeType: .steps5K))
        try context.save()

        let store = BadgeFetchSwitch()
        store.shouldFail = true
        let service = BadgeService(
            persistence: persistence,
            fetchEarnedBadges: { context in
                if store.shouldFail { throw CocoaError(.fileReadUnknown) }
                return try BadgeService.fetchNonDeletedBadges(in: context)
            }
        )

        // StepTrackingService passes the (empty) types it read in the same failed state.
        let earnedWhileFailing = service.earnedBadgeTypes()
        #expect(service.unlock(.steps5K, existingBadgeTypes: earnedWhileFailing) == false)
        #expect(service.unlock(.steps5K) == false)
        try context.save()
        #expect(try context.fetch(FetchDescriptor<EarnedBadge>()).count == 1)
        #expect(service.celebratedBadge == nil)

        store.shouldFail = false
        #expect(service.earnedBadgeTypes() == [.steps5K])
    }

    @Test("A badge list read during a failure does not override a recovered read at unlock")
    func unlockUsesRecoveredReadOverStaleEmptyTypes() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.mainContext
        context.insert(EarnedBadge(badgeType: .steps5K))
        try context.save()

        let store = BadgeFetchSwitch()
        store.shouldFail = true
        let service = BadgeService(
            persistence: persistence,
            fetchEarnedBadges: { context in
                if store.shouldFail { throw CocoaError(.fileReadUnknown) }
                return try BadgeService.fetchNonDeletedBadges(in: context)
            }
        )

        // The caller read while storage failed, then storage recovered before it unlocked.
        let staleTypes = service.earnedBadgeTypes()
        #expect(staleTypes.isEmpty)
        store.shouldFail = false

        #expect(service.unlock(.steps5K, existingBadgeTypes: staleTypes) == false)
        try context.save()
        #expect(try context.fetch(FetchDescriptor<EarnedBadge>()).count == 1)
        #expect(service.celebratedBadge == nil)
    }
}

@MainActor
private final class BadgeFetchSwitch {
    var shouldFail = false
}

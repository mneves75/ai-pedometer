import Foundation
import SwiftData

@MainActor
@Observable
final class BadgeService {
    private let persistence: PersistenceController
    private let saveModelContext: @MainActor (ModelContext) throws -> Void
    private let fetchEarnedBadges: @MainActor (ModelContext) throws -> [EarnedBadge]
    @ObservationIgnored private var didLoadEarnedBadges = false

    private(set) var earnedBadgesCache: [EarnedBadge] = []
    /// The badge just earned, until the user has seen it.
    private(set) var celebratedBadge: BadgeType?

    init(
        persistence: PersistenceController,
        saveModelContext: @escaping @MainActor (ModelContext) throws -> Void = { try $0.save() },
        fetchEarnedBadges: @escaping @MainActor (ModelContext) throws -> [EarnedBadge] = { context in
            try BadgeService.fetchNonDeletedBadges(in: context)
        }
    ) {
        self.persistence = persistence
        self.saveModelContext = saveModelContext
        self.fetchEarnedBadges = fetchEarnedBadges
        refreshEarnedBadges()
    }

    #if DEBUG
    /// Every badge earned, so the tracking refresh of a UI test cannot replace the celebrated one.
    func seedCelebrationForUITesting() {
        for type in BadgeType.allCases {
            persistence.container.mainContext.insert(EarnedBadge(badgeType: type))
        }
        refreshEarnedBadges()
        celebratedBadge = .steps5K
    }
    #endif

    func dismissCelebration() {
        celebratedBadge = nil
    }

    @discardableResult
    func refreshEarnedBadges() -> [EarnedBadge] {
        let context = persistence.container.mainContext
        do {
            let badges = try fetchEarnedBadges(context)
            let dedupedBadges = deduplicateBadges(badges)
            if dedupedBadges.count != badges.count {
                Loggers.badges.warning("badges.duplicate_entries_detected", metadata: [
                    "total": "\(badges.count)",
                    "deduped": "\(dedupedBadges.count)"
                ])
            }
            earnedBadgesCache = dedupedBadges
            didLoadEarnedBadges = true
            return earnedBadgesCache
        } catch {
            // Not "no badges": leave the cache unloaded so the next read retries, and so `unlock` cannot
            // insert a duplicate of a badge it merely failed to see.
            Loggers.badges.error("badges.fetch_failed", metadata: ["error": error.localizedDescription])
            earnedBadgesCache = []
            didLoadEarnedBadges = false
            return earnedBadgesCache
        }
    }

    static func fetchNonDeletedBadges(in context: ModelContext) throws -> [EarnedBadge] {
        try context.fetch(FetchDescriptor<EarnedBadge>(predicate: #Predicate { $0.deletedAt == nil }))
    }

    func earnedBadges() -> [EarnedBadge] {
        guard didLoadEarnedBadges else {
            return refreshEarnedBadges()
        }
        return earnedBadgesCache
    }

    func earnedBadgeTypes() -> Set<BadgeType> {
        Set(earnedBadges().map(\.badgeType))
    }

    @discardableResult
    func unlock(
        _ badgeType: BadgeType,
        metadata: [String: String] = [:],
        existingBadgeTypes: Set<BadgeType>? = nil
    ) -> Bool {
        let context = persistence.container.mainContext
        let knownTypes = earnedBadgeTypes()
        // A caller's `existingBadgeTypes` may itself come from a failed read, so existence must be
        // established here before inserting.
        guard didLoadEarnedBadges else {
            Loggers.badges.warning("badges.unlock_skipped_unknown_state", metadata: ["badge": badgeType.rawValue])
            return false
        }
        // Union, not preference: the caller's set can be empty from a read that failed before storage recovered.
        let earnedTypes = knownTypes.union(existingBadgeTypes ?? [])
        guard !earnedTypes.contains(badgeType) else {
            return false
        }
        let badge = EarnedBadge(badgeType: badgeType, metadata: metadata)
        context.insert(badge)
        do {
            try saveModelContext(context)
            Loggers.badges.info("badges.unlocked", metadata: [
                "badge": badgeType.rawValue
            ])
            refreshEarnedBadges()
            celebratedBadge = badgeType
            return true
        } catch {
            context.delete(badge)
            Loggers.badges.error("badges.unlock_failed", metadata: [
                "badge": badgeType.rawValue,
                "error": error.localizedDescription
            ])
            return false
        }
    }

    private func deduplicateBadges(_ badges: [EarnedBadge]) -> [EarnedBadge] {
        let grouped = Dictionary(grouping: badges, by: \.badgeType)
        return grouped.values.compactMap { group in
            group.max(by: { $0.earnedAt < $1.earnedAt })
        }
    }
}

import Foundation
import Observation
import SwiftData

struct SiteRecommendations {
    let avoid: [Location]
    let recommended: [Location]
    let allSorted: [Location]
}

/// How the "Recommended" list is computed. Stored in UserDefaults as a raw string.
enum RecommendationStrategy: String, CaseIterable, Identifiable {
    /// 3 least recently used individual sites.
    case bySite
    /// 3 least recently used body-part groups (bodyPart + side); the least
    /// recently used site within each group is recommended. Gives an entire
    /// body part a cooling-off period between uses even when the sites differ —
    /// e.g. prevents "L Thigh (Front)" right after "L Thigh (Side)".
    case byBodyPart
    /// Per-site least recently used, but any site whose (bodyPart, side) group
    /// was used within the last `cooldownCount` site changes sorts below all
    /// sites from groups that were not — deprioritized, never excluded, so
    /// recommendations stay non-empty. Fixes byBodyPart over-using sites on
    /// body parts with few sites.
    case byBodyPartCooldown

    static let storageKey = "recommendationStrategy"
    static let cooldownCountKey = "bodyPartCooldownCount"
    static let defaultCooldownCount = 2
    static let cooldownCountRange = 1...10

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bySite: return "By Site"
        case .byBodyPart: return "By Body Part"
        case .byBodyPartCooldown: return "Body Part Cooldown"
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> RecommendationStrategy {
        guard let raw = defaults.string(forKey: storageKey),
              let strategy = RecommendationStrategy(rawValue: raw) else {
            return .bySite
        }
        return strategy
    }

    /// `integer(forKey:)` returns 0 for a missing key, which would clamp to the
    /// range minimum instead of the default — read via `object(forKey:)` instead.
    static func loadCooldownCount(from defaults: UserDefaults = .standard) -> Int {
        let stored = defaults.object(forKey: cooldownCountKey) as? Int ?? defaultCooldownCount
        return min(max(stored, cooldownCountRange.lowerBound), cooldownCountRange.upperBound)
    }
}

enum PreviousNoteUpdate {
    case leaveUnchanged
    case replace(String?)
}

/// What to record as the reasons the previous (closing) site ended early.
enum PreviousProblemsUpdate {
    case leaveUnchanged
    case replace([SiteProblem])
}

/// Whether a closing site ended well short of the target duration, which
/// usually means something went wrong. The confirmation sheet uses it to
/// prompt for a problem only when one is likely.
enum EarlyChange {
    /// `@AppStorage` key for the threshold, as a percentage of the target.
    static let thresholdPercentKey = "earlyChangeThresholdPercent"
    /// A site that lasted less than this percentage of the target counts as early.
    static let defaultThresholdPercent = 75
    static let thresholdPercentRange = 5...95
    static let thresholdPercentStep = 5

    static func isEarly(
        durationHours: Double,
        targetHours: Double,
        thresholdPercent: Int = defaultThresholdPercent
    ) -> Bool {
        guard targetHours > 0 else { return false }
        return durationHours < targetHours * Double(thresholdPercent) / 100
    }
}

@MainActor
@Observable
final class SiteChangeViewModel {
    private let modelContext: ModelContext

    private(set) var recommendations = SiteRecommendations(avoid: [], recommended: [], allSorted: [])
    private(set) var activeSiteEntry: SiteChangeEntry?

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
        refresh()
    }

    func refresh() {
        let descriptor = FetchDescriptor<Location>(
            predicate: #Predicate<Location> { $0.isEnabled == true },
            sortBy: [SortDescriptor(\Location.sortOrder)]
        )
        let locations = (try? modelContext.fetch(descriptor)) ?? []
        recommendations = Self.computeRecommendations(
            locations: locations,
            strategy: RecommendationStrategy.load(),
            cooldownCount: RecommendationStrategy.loadCooldownCount()
        )
        activeSiteEntry = SiteChangeEntry.fetchActive(in: modelContext)
    }

    /// Sorts locations by most-recent-use descending, then splits into avoid/recommended lists.
    static func computeRecommendations(
        locations: [Location],
        strategy: RecommendationStrategy = .bySite,
        cooldownCount: Int = RecommendationStrategy.defaultCooldownCount
    ) -> SiteRecommendations {
        let sorted = sortedByRecencyDescending(locations)

        // Avoid: up to 3 most recently used (only those with history) — site-based in all modes
        let usedLocations = sorted.filter { !$0.safeEntries.isEmpty }
        let avoid = Array(usedLocations.prefix(3))
        let avoidIds = Set(avoid.map(\.id))

        let recommended: [Location]
        switch strategy {
        case .bySite:
            // Up to 3 least recently used / never-used sites, excluding avoid
            let candidates = sorted.filter { !avoidIds.contains($0.id) }
            recommended = Array(candidates.suffix(3).reversed())
        case .byBodyPart:
            recommended = byBodyPartRecommended(locations: locations, avoidIds: avoidIds)
        case .byBodyPartCooldown:
            recommended = cooldownRecommended(
                locations: locations,
                avoidIds: avoidIds,
                cooldownCount: cooldownCount
            )
        }

        // All locations sorted by sortOrder, with left before right within same zone
        let allSorted = locations.sorted { loc1, loc2 in
            if loc1.displayName == loc2.displayName {
                return Self.sideOrder(loc1.side) < Self.sideOrder(loc2.side)
            }
            return loc1.sortOrder < loc2.sortOrder
        }

        return SiteRecommendations(avoid: avoid, recommended: recommended, allSorted: allSorted)
    }

    private static func sortedByRecencyDescending(_ locations: [Location]) -> [Location] {
        locations.sorted { loc1, loc2 in
            switch (lastUsed(loc1), lastUsed(loc2)) {
            case (.some(let d1), .some(let d2)):
                return d1 > d2
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                return false
            }
        }
    }

    private struct BodyPartGroupKey: Hashable {
        let bodyPart: String
        let side: String?
    }

    private static func groupKey(_ location: Location) -> BodyPartGroupKey {
        BodyPartGroupKey(bodyPart: location.bodyPart, side: location.side)
    }

    private static func lastUsed(_ location: Location) -> Date? {
        location.safeEntries.map(\.startTime).max()
    }

    /// Never-used first, then oldest last use; ties broken by lowest sortOrder.
    private static func isLessRecentlyUsed(_ lhs: Location, _ rhs: Location) -> Bool {
        switch (lastUsed(lhs), lastUsed(rhs)) {
        case (.some(let d1), .some(let d2)) where d1 != d2:
            return d1 < d2
        case (.none, .some):
            return true
        case (.some, .none):
            return false
        default:
            return lhs.sortOrder < rhs.sortOrder
        }
    }

    /// Groups by (bodyPart, side), ranks groups least-recently-used first (group recency =
    /// most recent use across its sites; never-used groups sort oldest), then recommends the
    /// least recently used site within each of the stalest groups. Ranking by the group's
    /// *most* recent use is what enforces the cooling-off: any use of a body part pushes the
    /// whole part down the list, so its sibling sites aren't offered in quick succession.
    private static func byBodyPartRecommended(
        locations: [Location],
        avoidIds: Set<UUID>
    ) -> [Location] {
        let groups = Dictionary(grouping: locations) {
            BodyPartGroupKey(bodyPart: $0.bodyPart, side: $0.side)
        }
        let ranked = groups.values.sorted { lhs, rhs in
            let lhsDate = lhs.compactMap(Self.lastUsed).max()
            let rhsDate = rhs.compactMap(Self.lastUsed).max()
            switch (lhsDate, rhsDate) {
            case (.some(let d1), .some(let d2)) where d1 != d2:
                return d1 < d2
            case (.none, .some):
                return true
            case (.some, .none):
                return false
            default:
                return (lhs.map(\.sortOrder).min() ?? 0) < (rhs.map(\.sortOrder).min() ?? 0)
            }
        }

        var result: [Location] = []
        for group in ranked where result.count < 3 {
            if let pick = leastRecentlyUsedSite(in: group, excluding: avoidIds) {
                result.append(pick)
            }
        }
        return result
    }

    /// The least recently used site in a group. Avoid-listed sites are never picked.
    private static func leastRecentlyUsedSite(
        in group: [Location],
        excluding avoidIds: Set<UUID>
    ) -> Location? {
        group.filter { !avoidIds.contains($0.id) }
            .min(by: isLessRecentlyUsed)
    }

    /// Groups touched by any of the last `count` site changes across the given locations.
    private static func hotGroups(in locations: [Location], count: Int) -> Set<BodyPartGroupKey> {
        let stamped = locations.flatMap { location in
            location.safeEntries.map { (startTime: $0.startTime, key: groupKey(location)) }
        }
        let recent = stamped.sorted { $0.startTime > $1.startTime }.prefix(max(0, count))
        return Set(recent.map(\.key))
    }

    /// Per-site LRU, but sites whose (bodyPart, side) group was used within the last
    /// `cooldownCount` site changes sort below all sites from groups that were not.
    /// Hot sites are demoted, never excluded, so recommendations stay non-empty; when
    /// every group is hot the ordering degrades gracefully to plain per-site LRU.
    private static func cooldownRecommended(
        locations: [Location],
        avoidIds: Set<UUID>,
        cooldownCount: Int
    ) -> [Location] {
        let hot = hotGroups(in: locations, count: cooldownCount)
        let candidates = locations.filter { !avoidIds.contains($0.id) }
        let cool = candidates.filter { !hot.contains(groupKey($0)) }.sorted(by: isLessRecentlyUsed)
        let cooled = candidates.filter { hot.contains(groupKey($0)) }.sorted(by: isLessRecentlyUsed)
        return Array((cool + cooled).prefix(3))
    }

    private static func sideOrder(_ side: String?) -> Int {
        switch side {
        case "left": return 0
        case "right": return 1
        default: return 2
        }
    }

    func category(for location: Location) -> LocationCategory {
        if recommendations.avoid.contains(where: { $0.id == location.id }) {
            return .avoid
        }
        if recommendations.recommended.contains(where: { $0.id == location.id }) {
            return .recommended
        }
        return .neutral
    }

    func lastUsedDate(for location: Location) -> Date? {
        location.safeEntries.map(\.startTime).max()
    }

    /// Writes only values that differ, so an unchanged note or problem set
    /// never overwrites a newer edit synced from another device (or costs a
    /// CloudKit write). Skips an entry deleted (by sync or dedup) while the
    /// confirmation sheet was open.
    private func applyPreviousSiteUpdates(
        to target: SiteChangeEntry,
        note: PreviousNoteUpdate,
        problems: PreviousProblemsUpdate
    ) {
        guard !target.isDeleted, target.modelContext != nil else { return }
        if case .replace(let value) = note {
            let newNote = (value?.isEmpty ?? true) ? nil : value
            if target.note != newNote { target.note = newNote }
        }
        if case .replace(let newProblems) = problems,
           Set(target.safeProblems.map(\.id)) != Set(newProblems.map(\.id)) {
            target.problems = newProblems
        }
    }

    @discardableResult
    func logSiteChange(
        location: Location,
        note: String?,
        previousNote: PreviousNoteUpdate = .leaveUnchanged,
        previousProblems: PreviousProblemsUpdate = .leaveUnchanged,
        previousEntry: SiteChangeEntry? = nil,
        changeTime: Date? = nil
    ) -> Bool {
        modelContext.saveEdit {
            // nil means "now" — the common case of logging the change as it happens.
            // A past time backdates a change the user forgot to log.
            let changeTime = changeTime ?? Date()

            var activeEntry = SiteChangeEntry.fetchActive(in: modelContext)
            if let previousEntry, removeChangesLoggedAfter(changeTime, whileShowing: previousEntry) {
                activeEntry = previousEntry
            }

            // Close the previous active entry. One that started after the change
            // stays open, and the repair below ends the new entry where it began.
            if let activeEntry, activeEntry.startTime <= changeTime {
                activeEntry.endTime = changeTime
            }

            // The note and problems belong to the entry the user saw on the
            // confirmation sheet (`previousEntry`). It can differ from the active
            // one if a watch command logged a change while the sheet was open.
            if let target = previousEntry ?? activeEntry {
                applyPreviousSiteUpdates(to: target, note: previousNote, problems: previousProblems)
            }

            // Create the new entry
            let newEntry = SiteChangeEntry(
                startTime: changeTime,
                note: (note?.isEmpty ?? true) ? nil : note,
                location: location
            )
            modelContext.insert(newEntry)

            // Any other open entries (from History, CSV or another device) are
            // closed too, so only the newest site is active.
            SiteChangeEntry.closeSupersededActiveEntries(in: modelContext)
        }
    }
}

extension SiteChangeViewModel {
    /// The confirmation sheet showed `shown`, the site that was active when it
    /// opened. If the user backdated the change, and a watch command or
    /// another device logged a change after that time while the sheet was
    /// open, the phone's change wins: the other is the same change logged
    /// twice, so it is deleted, and `shown` is active again until `changeTime`.
    /// Keeping both would overlap them, counting that time twice (review §2.7).
    ///
    /// Returns whether it deleted anything. Doesn't save.
    private func removeChangesLoggedAfter(_ changeTime: Date, whileShowing shown: SiteChangeEntry) -> Bool {
        guard !shown.isDeleted, shown.modelContext != nil else { return false }
        let shownID = shown.id
        let shownStart = shown.startTime
        let descriptor = FetchDescriptor<SiteChangeEntry>(
            predicate: #Predicate<SiteChangeEntry> {
                $0.id != shownID && $0.startTime > changeTime && $0.startTime > shownStart
            }
        )
        guard let loggedMeanwhile = try? modelContext.fetch(descriptor), !loggedMeanwhile.isEmpty else {
            return false
        }
        for entry in loggedMeanwhile {
            modelContext.delete(entry)
        }
        return true
    }
}

extension ModelContext {
    /// Flush unrelated pending work first so rollback only discards this edit.
    /// Keep mutations synchronous so autosave can't split the operation.
    func saveEdit(
        commit: (ModelContext) throws -> Void = { try $0.save() },
        _ edit: () -> Void
    ) -> Bool {
        do {
            if hasChanges { try save() }
        } catch {
            return false
        }

        edit()
        do {
            try commit(self)
            return true
        } catch {
            rollback()
            return false
        }
    }
}

import Foundation

/// Rotation time: how long a location rests between one selection and the
/// next selection of that same location, i.e. how long it takes the user to
/// cycle back to a site.
///
/// - Each gap runs from one entry's `startTime` to the next entry's
///   `startTime` at the same location, so it includes the time the site was
///   worn as well as the time it rested.
/// - A gap belongs to the later selection, so it counts in a time window when
///   that later selection's `startTime` is in the window. The earlier
///   selection may be before the window.
/// - The active site counts: its selection is a real return to that location.
///   A location that hasn't been reused yet contributes nothing, since its
///   current rest hasn't ended.
/// - No anomaly filtering: a quick return to a site is real rotation
///   behaviour, not a data error.
@MainActor
enum RotationTime {
    /// Hours between consecutive selections of the same location, for every
    /// later selection whose start is on or after `start` (all when nil).
    /// Each inner array holds one location's selection times, in any order.
    static func gapHours(selectionsByLocation: [[Date]], since start: Date?) -> [Double] {
        selectionsByLocation.flatMap { selections -> [Double] in
            let sorted = selections.sorted()
            return zip(sorted, sorted.dropFirst()).compactMap { previous, next in
                if let start, next < start { return nil }
                return next.timeIntervalSince(previous) / 3600.0
            }
        }
    }

    /// Median rotation time in hours over `locations`, or nil when no location
    /// was reused in the window.
    static func medianHours(of locations: [Location], since start: Date?) -> Double? {
        let selections = locations.map { $0.safeEntries.map(\.startTime) }
        return StatisticsViewModel.computeMedian(gapHours(selectionsByLocation: selections, since: start))
    }
}

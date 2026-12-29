import Foundation
import SwiftData
import ReachCore

/// Rebuilds the explored hexagons from the saved fixes.
///
/// The hexagons are written live, as fixes arrive, and nothing ever went
/// back over them. So every ride recorded before riding was excluded is
/// still in the totals, in the percentages, and in whatever "new today"
/// reported on the day it was ridden — and improving the rules changed
/// none of it. The streets are rebuilt from the fixes on every rules
/// change; the hexagons were not, and they are the figures on the You
/// page.
///
/// The fixes themselves are never touched. They are the record; the cells
/// are a summary of it, and a summary can always be computed again.
@MainActor
struct HexagonRebuild {
    /// Raised whenever the walking rules change, which is what makes the
    /// old summary wrong.
    static let rulesVersion = 1
    private static let key = "reach.cells.rebuiltFor"

    let store: RecordingStore
    let history: ActivityHistory?

    static func isNeeded(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.integer(forKey: key) < rulesVersion
    }

    /// Recomputes every cell, then replaces the stored set in one go.
    ///
    /// The order matters for safety. Everything is worked out in memory
    /// first, while the database is untouched, so a crash or a kill during
    /// the long part changes nothing and the rebuild simply runs again
    /// next launch. Only once the new set is complete is the old one
    /// swapped for it, in a single save: either all of the new cells are
    /// there or none of them are, and there is no moment in between where
    /// the app is left with a half-built map. The version is written last,
    /// so an interrupted rebuild is never recorded as a finished one.
    func run(now: Date = Date(), defaults: UserDefaults = .standard) {
        let fixes = store.samples(since: .distantPast)
        guard !fixes.isEmpty else {
            defaults.set(Self.rulesVersion, forKey: Self.key)
            return
        }

        let spells = history?.spells(from: Date(timeIntervalSince1970: fixes[0].timestamp),
                                     to: now) ?? []
        let walks = TravelJudge().walks(in: fixes, spells: spells)

        // A pass through a cell is counted the same way the live recorder
        // counts it, so a rebuilt figure and a freshly recorded one mean
        // the same thing.
        var tracer = CoverageTracer()
        var rebuilt: [Int64: (passes: Int, first: Double, last: Double)] = [:]
        for walk in walks {
            tracer.breakTrace()
            for sample in walk {
                for touch in tracer.add(sample) {
                    let id = Int64(bitPattern: touch.cell)
                    if var seen = rebuilt[id] {
                        if CellVisitRule.countsAsNewPass(lastVisit: seen.last,
                                                         now: touch.timestamp) {
                            seen.passes += 1
                        }
                        seen.first = min(seen.first, touch.timestamp)
                        seen.last = max(seen.last, touch.timestamp)
                        rebuilt[id] = seen
                    } else {
                        rebuilt[id] = (1, touch.timestamp, touch.timestamp)
                    }
                }
            }
        }

        let before = store.allCells().count
        store.replaceCells(with: rebuilt)
        defaults.set(Self.rulesVersion, forKey: Self.key)
        store.log("rebuild",
                  "Hexagons rebuilt from \(fixes.count) saved fixes: "
                  + "\(before) before, \(rebuilt.count) after",
                  battery: nil, important: true)
    }
}

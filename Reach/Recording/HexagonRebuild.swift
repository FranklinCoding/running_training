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
    /// 2: the subway, for the same reason the snapping rules moved to 7.
    /// The hexagons were counted from stretches the judge has since stopped
    /// calling walking, and they are what the percentages are made of.
    static let rulesVersion = 5
    private static let key = "reach.cells.rebuiltFor"

    let store: RecordingStore
    let history: ActivityHistory?

    static func isNeeded(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.integer(forKey: key) < rulesVersion
    }

    /// One rebuild per launch, however many reasons there are for it.
    ///
    /// A rules change and late evidence are both reasons to recompute the
    /// summary, and recomputing it twice gives the same answer at twice the
    /// price. The flag is per process: a rules change is written down, so
    /// it does not come back, and late evidence is asked about once a
    /// launch anyway.
    private static var alreadyRan = false

    /// Recomputes every cell, then replaces the stored set in one go.
    ///
    /// The order matters for safety. Everything is worked out in memory
    /// first, while the database is untouched, so a crash or a kill during
    /// the long part changes nothing and the rebuild simply runs again
    /// next launch. Only once the new set is complete is the old one
    /// swapped for it, in a single save: either all of the new cells are
    /// there or none of them are, and there is no moment in between where
    /// the app is left with a half-built map. The version is written last,
    /// and only if that save actually reached the disk — marking the work
    /// as done over a save that threw would leave the wrong summary in
    /// place and never look at it again.
    ///
    /// The reading of the fixes and the tracing of the cells happen off the
    /// main thread. Only bytes and plain values cross: the payloads go out
    /// undecoded and a dictionary of cell totals comes back, and the one
    /// thing that touches SwiftData — the swap — runs here, where SwiftData
    /// is. On a long record this was seconds of decoding and H3 arithmetic
    /// on the main thread at launch, which is the map not drawing.
    @discardableResult
    func run(now: Date = Date(), defaults: UserDefaults = .standard,
             oncePerLaunch: Bool = true) async -> Bool {
        if oncePerLaunch {
            guard !Self.alreadyRan else { return false }
            Self.alreadyRan = true
        }

        let (payloads, unsaved) = store.payloads(since: .distantPast)
        guard !payloads.isEmpty || !unsaved.isEmpty else {
            defaults.set(Self.rulesVersion, forKey: Self.key)
            return true
        }

        // The window the evidence covers has to be known before the spells
        // can be asked for, and that needs the first fix. Decoding one
        // batch for it is cheaper than decoding all of them here.
        let firstFix = (try? PointCodec.decode(payloads.first ?? Data()))?.first?.timestamp
            ?? unsaved.first?.timestamp
        guard let firstFix else {
            defaults.set(Self.rulesVersion, forKey: Self.key)
            return true
        }
        let from = Date(timeIntervalSince1970: firstFix)
        let spells = history?.spells(from: from, to: now) ?? []
        let steps = history?.steps(from: from, to: now) ?? []

        let traced = await Self.trace(payloads: payloads, unsaved: unsaved,
                                      spells: spells, steps: steps)

        let before = store.allCells().count
        guard store.replaceCells(with: traced.cells) else {
            store.log("rebuild",
                      "Hexagons could not be rebuilt: the save failed, so the old "
                      + "figures stand and it will be tried again",
                      battery: nil, important: true)
            return false
        }
        defaults.set(Self.rulesVersion, forKey: Self.key)
        store.log("rebuild",
                  "Hexagons rebuilt from \(traced.fixes) saved fixes: "
                  + "\(before) before, \(traced.cells.count) after",
                  battery: nil, important: true)
        return true
    }

    /// The expensive half, with nothing of SwiftData's in it.
    private static func trace(payloads: [Data], unsaved: [LocationSample],
                              spells: [GapWitness.Spell], steps: [TravelJudge.Steps])
        async -> (cells: [Int64: (passes: Int, first: Double, last: Double)], fixes: Int) {
        await Task.detached(priority: .utility) {
            var fixes: [LocationSample] = []
            for payload in payloads {
                fixes.append(contentsOf: (try? PointCodec.decode(payload)) ?? [])
            }
            fixes.append(contentsOf: unsaved)
            fixes.sort { $0.timestamp < $1.timestamp }
            let walks = TravelJudge().walks(in: fixes, spells: spells, steps: steps)

            // A pass through a cell is counted the same way the live
            // recorder counts it, so a rebuilt figure and a freshly
            // recorded one mean the same thing.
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
            return (rebuilt, fixes.count)
        }.value
    }
}

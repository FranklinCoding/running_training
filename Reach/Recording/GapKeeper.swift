import Foundation
import Observation
import ReachCore
import SwiftData

/// Finds the gaps in what was recorded, keeps what the phone remembers
/// about each one, and — separately, and only afterwards — decides what
/// if anything to draw.
///
/// The two halves run on different clocks on purpose. **Keeping** is
/// urgent: iOS forgets after about a week, so every gap it can still
/// answer about is written down at the first opportunity, whether or not
/// the street network is loaded or anything is ever guessed. **Deciding**
/// is not urgent at all, and can be done again whenever the guessing
/// improves, because the evidence is already safe.
///
/// Neither half ever touches a recorded fix.
@Observable
@MainActor
final class GapKeeper {
    private(set) var kept = 0
    private(set) var filled = 0
    private(set) var unsure = 0
    private(set) var leftAlone = 0
    /// Metres of street drawn from a guess rather than recorded.
    private(set) var inferredMetres = 0.0
    private(set) var working = false

    @ObservationIgnored private let store: RecordingStore
    @ObservationIgnored private let witness = MotionWitness()

    /// Set once the services are built.
    weak var history: ActivityHistory?

    init(store: RecordingStore) {
        self.store = store
    }

    var context: ModelContext { store.context }

    // MARK: Keeping the evidence

    /// Writes down what the phone still remembers about every gap it has
    /// not already been asked about. Cheap, and the part that cannot wait.
    func keepWhatIsStillRemembered() async {
        guard !working else { return }
        working = true
        defer { working = false }

        let since = Date(timeIntervalSinceNow: -MotionWitness.remembers)
        let samples = store.samples(since: since)
        guard samples.count > 1 else { return }

        // Long gaps are judged by how much of them was spent walking, so a
        // short walk inside a long stop is found rather than thrown away
        // for being inside three hours of sitting.
        let history = spellsAround(samples)
        let gaps = GapFinder.gaps(in: samples, spells: history)
            .filter { MotionWitness.stillRemembered($0) }
        guard !gaps.isEmpty else { return }
        let known = Dictionary(existing().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        var added = 0, retried = 0, failed = 0
        for gap in gaps {
            let record = known[gap.id]
            // Already answered: leave it alone forever. Only a gap nobody
            // could answer about is worth asking again, and only while
            // iOS still has the history to answer from.
            // Already answered, or holding evidence from a version that
            // had no way to say so: leave it alone. Records written
            // before `answered` existed default to false, so without this
            // every one of them is asked about again — and a retry fails
            // exactly when the gap has aged past the week iOS keeps,
            // which is when the stored evidence is the only copy left.
            if let record, record.answered || record.holdsEvidence { continue }
            let answer = await witness.witness(for: gap)
            let reading: GapWitness
            let answered: Bool
            switch answer {
            case .answered(let w):
                reading = w
                answered = true
            case .couldNotAsk(let w):
                reading = w
                answered = false
                failed += 1
            }
            guard let data = try? JSONEncoder().encode(reading) else { continue }
            if let record {
                // A failed query never overwrites what is already stored.
                // Nothing is learned by it, and an empty witness written
                // over a real one cannot be undone: iOS will not have the
                // history a second time.
                guard answered else {
                    record.attempts += 1
                    continue
                }
                record.witness = data
                record.answered = true
                record.attempts += 1
                retried += 1
            } else {
                let fresh = GapRecord(id: gap.id,
                                      start: Date(timeIntervalSince1970: gap.start),
                                      end: Date(timeIntervalSince1970: gap.end),
                                      witness: data)
                fresh.answered = answered
                fresh.attempts = 1
                context.insert(fresh)
                added += 1
            }
        }
        if added > 0 || retried > 0 {
            store.save()
            var said = "Kept what the phone remembers about \(added) gap"
                + (added == 1 ? "" : "s")
            if retried > 0 { said += ", and got an answer at last for \(retried)" }
            store.log("gaps", said, battery: nil)
        }
        if failed > 0 {
            store.save()
            store.log("gaps", "Could not ask about \(failed) gap"
                      + (failed == 1 ? "" : "s") + " — will try again", battery: nil)
        }
        refreshCounts()
    }

    // MARK: Deciding what to draw

    /// Gaps that have evidence kept but nothing decided about them yet,
    /// ready to be handed to whoever is holding the street network.
    func pending(all: Bool = false) -> [(id: String, gap: Gap, witness: GapWitness)] {
        let samples = store.samples(since: Date(timeIntervalSinceNow: -MotionWitness.remembers))
        let byID = Dictionary(GapFinder.gaps(in: samples, spells: spellsAround(samples))
                                .map { ($0.id, $0) },
                              uniquingKeysWith: { a, _ in a })
        var waiting: [(String, Gap, GapWitness)] = []
        for record in existing() {
            if all { record.forgetTheVerdict() }
            guard record.verdict == nil, record.answered else { continue }
            guard let gap = byID[record.id], let reading = record.reading() else { continue }
            waiting.append((record.id, gap, reading))
        }
        return waiting
    }

    /// Writes down what was decided. The evidence is not touched.
    func record(_ decisions: [(id: String, guess: RouteGuess, metres: Double,
                               shape: [GeoCoordinate], runs: [SnapEngine.StoredRun])]) {
        guard !decisions.isEmpty else { return }
        let byID = Dictionary(existing().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for decision in decisions {
            guard let record = byID[decision.id] else { continue }
            record.verdict = decision.guess.verdict.rawValue
            record.reason = decision.guess.reason
            record.decidedAt = .now
            if !decision.guess.routes.isEmpty {
                record.routes = try? JSONEncoder().encode(decision.guess.routes)
            }
            if decision.guess.verdict == .filled {
                record.metres = decision.metres
            }
            // Kept whatever the verdict, so that turning drawing on shows
            // the soft areas too without re-running every guess.
            if !decision.shape.isEmpty, decision.guess.verdict != .left {
                record.shape = try? JSONEncoder().encode(decision.shape)
            }
            if !decision.runs.isEmpty {
                record.stretches = try? JSONEncoder().encode(decision.runs)
            }
        }
        store.save()
        store.log("gaps", "Decided \(decisions.count) gap"
                  + (decisions.count == 1 ? "" : "s"), battery: nil)
        refreshCounts()
    }

    // MARK: Reading back

    func existing() -> [GapRecord] {
        (try? context.fetch(FetchDescriptor<GapRecord>(
            sortBy: [SortDescriptor(\.start)]))) ?? []
    }

    func refreshCounts() {
        let records = existing()
        kept = records.count
        filled = records.filter { $0.verdict == RouteGuess.Verdict.filled.rawValue }.count
        unsure = records.filter { $0.verdict == RouteGuess.Verdict.unsure.rawValue }.count
        leftAlone = records.filter { $0.verdict == RouteGuess.Verdict.left.rawValue }.count
        inferredMetres = records.compactMap(\.metres).reduce(0, +)
    }

    /// What to say in Settings. Deliberately plain: somebody looking at a
    /// map wants to know how much of it is a guess.
    /// The stored activity history covering a run of fixes.
    private func spellsAround(_ samples: [LocationSample]) -> [GapWitness.Spell] {
        guard let first = samples.first?.timestamp,
              let last = samples.last?.timestamp else { return [] }
        return history?.spells(from: Date(timeIntervalSince1970: first),
                               to: Date(timeIntervalSince1970: last)) ?? []
    }

    /// Decided gaps as stretches the snapping can draw and count.
    ///
    /// Filled ones go in as sure stretches, so they light their streets
    /// and count towards the percentages, the mileage and the blocks —
    /// which is the point: a street drawn as walked that the numbers do
    /// not know about is a map arguing with itself. Unsure ones go in as
    /// doubtful stretches, which the explored network already knows to
    /// draw soft and count towards nothing.
    func decidedStretches() -> [MapMatcher.Run] {
        guard GapDrawing.isOn else { return [] }
        return existing().flatMap { record -> [MapMatcher.Run] in
            guard let verdict = record.verdict,
                  verdict != RouteGuess.Verdict.left.rawValue else { return [] }
            return record.drawnStretches().map(\.run)
        }
    }

    /// The lines to draw: filled ones to paint like any other walking,
    /// unsure ones to show soft. Nothing here is counted — a guessed route
    /// never becomes a stored fix, so percentages, mileage and blocks
    /// cannot see it at all. That is the whole reason it is kept over
    /// here instead of being written into the track.
    func linesToDraw() -> (filled: [[GeoCoordinate]], unsure: [[GeoCoordinate]]) {
        guard GapDrawing.isOn else { return ([], []) }
        var filled: [[GeoCoordinate]] = [], unsure: [[GeoCoordinate]] = []
        for record in existing() {
            guard let shape = record.drawnShape(), shape.count > 1 else { continue }
            switch record.verdict {
            case RouteGuess.Verdict.filled.rawValue: filled.append(shape)
            case RouteGuess.Verdict.unsure.rawValue: unsure.append(shape)
            default: break
            }
        }
        return (filled, unsure)
    }

    func describedBriefly(walkedMetres: Double) -> String {
        guard kept > 0 else { return "None" }
        guard filled > 0 else { return "\(kept) gaps, none filled in" }
        // Measured against every street ever walked, not against today's
        // distance. Against one day's walking a few hundred guessed metres
        // read as a third of the map, which is not what anybody looking at
        // the figure wants to know. The snapped total already excludes the
        // unsure stretches, so this is filled-in ground as a share of all
        // the ground the map shows.
        let share = walkedMetres > 0 ? inferredMetres / walkedMetres : 0
        return String(format: "%.1f%% of the map (%d filled, %d unsure, %d left alone)",
                      share * 100, filled, unsure, leftAlone)
    }
}

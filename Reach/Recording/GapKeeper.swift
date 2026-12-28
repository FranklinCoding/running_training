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

        let gaps = GapFinder.gaps(in: samples).filter { MotionWitness.stillRemembered($0) }
        guard !gaps.isEmpty else { return }
        let known = Set(existing().map(\.id))

        var added = 0
        for gap in gaps where !known.contains(gap.id) {
            let reading = await witness.witness(for: gap)
            guard let data = try? JSONEncoder().encode(reading) else { continue }
            context.insert(GapRecord(id: gap.id,
                                     start: Date(timeIntervalSince1970: gap.start),
                                     end: Date(timeIntervalSince1970: gap.end),
                                     witness: data))
            added += 1
        }
        if added > 0 {
            store.save()
            store.log("gaps", "Kept what the phone remembers about \(added) gap"
                      + (added == 1 ? "" : "s"), battery: nil)
        }
        refreshCounts()
    }

    // MARK: Deciding what to draw

    /// Gaps that have evidence kept but nothing decided about them yet,
    /// ready to be handed to whoever is holding the street network.
    func pending(all: Bool = false) -> [(id: String, gap: Gap, witness: GapWitness)] {
        let samples = store.samples(since: Date(timeIntervalSinceNow: -MotionWitness.remembers))
        let byID = Dictionary(GapFinder.gaps(in: samples).map { ($0.id, $0) },
                              uniquingKeysWith: { a, _ in a })
        var waiting: [(String, Gap, GapWitness)] = []
        for record in existing() {
            if all { record.forgetTheVerdict() }
            guard record.verdict == nil else { continue }
            guard let gap = byID[record.id], let reading = record.reading() else { continue }
            waiting.append((record.id, gap, reading))
        }
        return waiting
    }

    /// Writes down what was decided. The evidence is not touched.
    func record(_ decisions: [(id: String, guess: RouteGuess, metres: Double)]) {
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
    func describedBriefly(walkedMetres: Double) -> String {
        guard kept > 0 else { return "None" }
        guard filled > 0 else { return "\(kept) gaps, none filled in" }
        let share = walkedMetres > 0 ? inferredMetres / (walkedMetres + inferredMetres) : 0
        return String(format: "%.1f%% of the map (%d filled, %d unsure, %d left alone)",
                      share * 100, filled, unsure, leftAlone)
    }
}

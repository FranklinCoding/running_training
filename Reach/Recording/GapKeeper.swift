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
    /// The fixes and the history behind them, for whoever needs to judge
    /// the day afresh — asking about a gap has to know which stretches
    /// were rides, and only the judge can say.
    func samplesAndSpells() -> (samples: [LocationSample], spells: [GapWitness.Spell]) {
        let samples = store.samples(since: Date(timeIntervalSinceNow: -MotionWitness.remembers))
        return (samples, spellsAround(samples))
    }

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
        existing().flatMap { record -> [MapMatcher.Run] in
            // A route you confirmed or drew counts, always. Automatic
            // guessing stays off because it is right 92.7% of the time and
            // nobody checks it; this was checked by the person who walked
            // there, which is a different kind of evidence altogether.
            if record.isYours { return record.drawnStretches().map(\.run) }
            guard GapDrawing.isOn else { return [] }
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
        var filled: [[GeoCoordinate]] = [], unsure: [[GeoCoordinate]] = []
        for record in existing() {
            guard let shape = record.drawnShape(), shape.count > 1 else { continue }
            if record.isYours {
                // Drawn like ordinary walking, because that is what it is:
                // somebody saying where they went.
                filled.append(shape)
                continue
            }
            guard GapDrawing.isOn else { continue }
            switch record.verdict {
            case RouteGuess.Verdict.filled.rawValue: filled.append(shape)
            case RouteGuess.Verdict.unsure.rawValue: unsure.append(shape)
            default: break
            }
        }
        return (filled, unsure)
    }

    // MARK: Asking you about the gaps

    /// One gap, with whatever there is to say about it.
    struct Question: Identifiable, Sendable {
        var id: String
        var start: Date
        var end: Date
        var gap: Gap
        var witness: GapWitness
        /// Where the fixes stop and start again, for the map to centre on.
        var from: GeoCoordinate
        var to: GeoCoordinate
    }

    /// A run of gaps that belong to one walk, asked about together.
    ///
    /// So that a long walk with four holes in it is one conversation and
    /// not four. Gaps are of the same walk when there is no more than an
    /// hour between the end of one and the start of the next, which is the
    /// same rest a walk is allowed elsewhere.
    struct Walk: Identifiable, Sendable {
        var id: String { questions.first?.id ?? "none" }
        var questions: [Question]
        var start: Date { questions.first?.start ?? .distantPast }
        var end: Date { questions.last?.end ?? .distantPast }
    }

    /// Longest break between two gaps that still makes them one walk.
    nonisolated static let sameWalkWithin: TimeInterval = 3_600

    /// How much recorded time either side of a gap is read back with it.
    ///
    /// Enough for the judge to see a ride that began before the gap and
    /// ended after it, which is what rules out offering a walking route
    /// across one. Three quarters of an hour covers any subway journey in
    /// the city and most drives; beyond that the cost of reading it starts
    /// to matter and the evidence stops being about this gap.
    static let readAround: TimeInterval = 2_700

    // MARK: Working the questions out away from the main thread

    /// Everything a run of nearby gaps is judged from, as plain values.
    ///
    /// Gathered on the main actor, because that is where SwiftData lives,
    /// and then handed over whole: the decoding of the fixes, the finding
    /// of each gap and the judging of the rides around them all happen off
    /// the thread that draws. Opening the screen used to decode a week of
    /// fixes and judge the whole of it where the map is drawn, which is a
    /// visible stall before the first question appears.
    ///
    /// Gaps are gathered in runs rather than one at a time because the
    /// gaps of one walk are minutes apart and their windows are the better
    /// part of an hour wide, so read separately they are four copies of the
    /// same fixes, decoded four times and judged four times.
    struct Evidence: Sendable {
        /// One gap, and what was written down about it at the time.
        struct Waiting: Sendable {
            var id: String
            var start: Double
            var end: Double
            var witness: GapWitness
            var postponed: Bool = false
            /// The route somebody already answered with, for relining it.
            var route: [Int32] = []
        }

        /// The recorded fixes and history around a run of gaps.
        struct Slice: Sendable {
            var gaps: [Waiting] = []
            var payloads: [Data] = []
            var unsaved: [LocationSample] = []
            var spells: [GapWitness.Spell] = []
            var steps: [TravelJudge.Steps] = []
        }

        var slices: [Slice] = []
        var isEmpty: Bool { slices.allSatisfy { $0.gaps.isEmpty } }
        var count: Int { slices.reduce(0) { $0 + $1.gaps.count } }
    }

    /// The evidence for the gaps still waiting on an answer.
    ///
    /// Every one of them, however old. The questions used to be built by
    /// re-finding the gaps in the last six and a half days of fixes, so a
    /// gap that aged past the week Core Motion remembers simply disappeared
    /// from the screen — even though the record and the fixes either side
    /// of it were both still on disk, and the record is the only copy of
    /// the evidence there will ever be. Now each record is read back on its
    /// own terms, out of the hour or so around it.
    func evidenceForQuestions() -> Evidence {
        evidence(for: existing().filter { $0.isWaitingOnYou })
    }

    /// The evidence for answers already given, so their lines can be laid
    /// out again without asking about them a second time.
    func evidenceForRelining() -> Evidence {
        evidence(for: existing().filter { $0.isYours && !$0.chosenRoute.isEmpty })
    }

    private func evidence(for records: [GapRecord]) -> Evidence {
        let ordered = records.sorted { $0.start < $1.start }
        var runs: [[GapRecord]] = []
        for record in ordered {
            if let last = runs.last?.last,
               record.start.timeIntervalSince(last.end) <= Self.readAround {
                runs[runs.count - 1].append(record)
            } else {
                runs.append([record])
            }
        }

        var slices: [Evidence.Slice] = []
        for run in runs {
            guard let first = run.first, let last = run.max(by: { $0.end < $1.end })
            else { continue }
            let from = first.start.addingTimeInterval(-Self.readAround)
            let to = last.end.addingTimeInterval(Self.readAround)
            let (payloads, unsaved) = store.payloads(from: from, to: to)
            guard !payloads.isEmpty || !unsaved.isEmpty else { continue }
            let gaps = run.compactMap { record -> Evidence.Waiting? in
                guard let reading = record.reading() else { return nil }
                return Evidence.Waiting(id: record.id,
                                        start: record.start.timeIntervalSince1970,
                                        end: record.end.timeIntervalSince1970,
                                        witness: reading,
                                        postponed: record.postponedAt != nil,
                                        route: record.chosenRoute)
            }
            guard !gaps.isEmpty else { continue }
            slices.append(Evidence.Slice(gaps: gaps, payloads: payloads, unsaved: unsaved,
                                         spells: history?.spells(from: from, to: to) ?? [],
                                         steps: history?.steps(from: from, to: to) ?? []))
        }
        return Evidence(slices: slices)
    }

    /// The questions, and the rides that must not be offered a route
    /// across, worked out from the evidence. Pure, and nowhere near the
    /// main actor.
    nonisolated static func askable(from evidence: Evidence)
        -> (walks: [Walk], rides: [TravelJudge.Stretch]) {
        var questions: [Question] = []
        var postponed = Set<String>()
        var rides: [TravelJudge.Stretch] = []
        for slice in evidence.slices {
            let samples = fixes(in: slice)
            guard !samples.isEmpty else { continue }
            // The rides around these gaps, read from their own fixes. Core
            // Motion alone cannot rule a train out — underground it reports
            // stationary or walking — so the judge is asked, and it is
            // given the step counts as well, which is what lets it find
            // the same rides the map found.
            rides += TravelJudge()
                .judge(samples, spells: slice.spells, steps: slice.steps)
                .filter { $0.travel == .riding }
            for waiting in slice.gaps {
                guard let ends = endsOfGap(waiting, in: samples) else { continue }
                let gap = Gap(before: ends.before, after: ends.after)
                if waiting.postponed { postponed.insert(waiting.id) }
                questions.append(Question(
                    id: waiting.id,
                    start: Date(timeIntervalSince1970: waiting.start),
                    end: Date(timeIntervalSince1970: waiting.end),
                    gap: gap, witness: waiting.witness,
                    from: gap.before.coordinate, to: gap.after.coordinate))
            }
        }
        // Postponed ones go last: saying "not now" should move a question
        // out of the way, not delete it.
        let waiting = questions.filter { !postponed.contains($0.id) }
        let later = questions.filter { postponed.contains($0.id) }
        rides.sort { $0.start < $1.start }
        return (group(waiting) + group(later), rides)
    }

    /// The stored route of each answer, with where its walk began, for
    /// laying the line out again in walking order.
    nonisolated static func answeredRoutes(from evidence: Evidence)
        -> [(id: String, route: [Int32], from: GeoCoordinate)] {
        var found: [(String, [Int32], GeoCoordinate)] = []
        for slice in evidence.slices {
            let samples = fixes(in: slice)
            for waiting in slice.gaps where !waiting.route.isEmpty {
                guard let ends = endsOfGap(waiting, in: samples) else { continue }
                found.append((waiting.id, waiting.route, ends.before.coordinate))
            }
        }
        return found
    }

    private nonisolated static func fixes(in slice: Evidence.Slice) -> [LocationSample] {
        var samples: [LocationSample] = []
        for payload in slice.payloads {
            samples.append(contentsOf: (try? PointCodec.decode(payload)) ?? [])
        }
        samples.append(contentsOf: slice.unsaved)
        return samples.sorted { $0.timestamp < $1.timestamp }
    }

    /// The last fix before a gap and the first one after it.
    ///
    /// Both have to be close to the times written down, or this is not the
    /// gap the record is about: fixes get thinned out and a batch can be
    /// missing, and bracketing a two-minute silence with fixes an hour
    /// apart would put a question on the screen about a journey nobody
    /// made.
    private nonisolated static func endsOfGap(_ waiting: Evidence.Waiting,
                                              in samples: [LocationSample])
        -> (before: LocationSample, after: LocationSample)? {
        guard let before = samples.last(where: { $0.timestamp <= waiting.start + 1 }),
              let after = samples.first(where: { $0.timestamp >= waiting.end - 1 }),
              abs(before.timestamp - waiting.start) <= 120,
              abs(after.timestamp - waiting.end) <= 120,
              after.timestamp > before.timestamp else { return nil }
        return (before, after)
    }

    /// The gaps still waiting on an answer, grouped by walk, oldest first.
    ///
    /// On the main actor, and so only for tests and for callers with
    /// nothing else to do: the screen goes through `evidenceForQuestions`
    /// and `askable` so that none of this runs where the map is drawn.
    func walksToFix() -> [Walk] {
        Self.askable(from: evidenceForQuestions()).walks
    }

    private nonisolated static func group(_ questions: [Question]) -> [Walk] {
        var walks: [Walk] = []
        for question in questions.sorted(by: { $0.start < $1.start }) {
            if var last = walks.last,
               question.start.timeIntervalSince(last.end) <= Self.sameWalkWithin {
                last.questions.append(question)
                walks[walks.count - 1] = last
            } else {
                walks.append(Walk(questions: [question]))
            }
        }
        return walks
    }

    /// Writes down the route you chose for a gap.
    ///
    /// Kept apart from the recorded fixes, which are never added to: the
    /// track is a measurement and this is testimony, and the two must stay
    /// told apart or a rebuild cannot tell which is which.
    func keepYourAnswer(id: String, route: [Int32], shape: [GeoCoordinate],
                        metres: Double, runs: [SnapEngine.StoredRun], drawn: Bool) {
        guard let record = existing().first(where: { $0.id == id }) else { return }
        record.chosen = try? JSONEncoder().encode(route)
        record.confirmedAt = .now
        record.drawnByHand = drawn
        record.dismissed = false
        record.postponedAt = nil
        record.shape = try? JSONEncoder().encode(shape)
        record.stretches = try? JSONEncoder().encode(runs)
        record.metres = metres
        store.save()
        store.log("gaps", drawn ? "You drew a route across a gap"
                                : "You confirmed a route across a gap", battery: nil)
        refreshCounts()
    }

    /// You said you did not walk it.
    func keepNo(id: String) {
        guard let record = existing().first(where: { $0.id == id }) else { return }
        record.undoYourAnswer()
        record.dismissed = true
        store.save()
        refreshCounts()
    }

    /// You said not now.
    func keepNotNow(id: String) {
        guard let record = existing().first(where: { $0.id == id }) else { return }
        record.postponedAt = .now
        store.save()
    }

    /// Takes your answer back.
    func undo(id: String) {
        guard let record = existing().first(where: { $0.id == id }) else { return }
        record.undoYourAnswer()
        store.save()
        store.log("gaps", "You took back a route across a gap", battery: nil)
        refreshCounts()
    }

    /// The gaps you have answered, newest first, for undoing.
    func yourAnswers() -> [GapRecord] {
        existing().filter { $0.isYours }.sorted { ($0.confirmedAt ?? .distantPast)
            > ($1.confirmedAt ?? .distantPast) }
    }

    /// The gaps still waiting on an answer, by name.
    ///
    /// Cheap, and nothing like `walksToFix`: it reads the records and
    /// nothing else. The screen needs it to drop a walk from the list the
    /// moment it is answered, which must not cost a search of the street
    /// network.
    func openQuestions() -> Set<String> {
        Set(existing().filter { $0.isWaitingOnYou }.map(\.id))
    }

    /// The gaps you said you did not walk, newest first.
    ///
    /// Kept in sight rather than silently dropped. "No" is an answer, and
    /// an answer somebody gave by mistake has to be takeable back — the
    /// same `undo` as a confirmed route, because dismissing is stored the
    /// same way: the question is still there, with its evidence, and all
    /// that changes is whether it is asked.
    func notWalked() -> [GapRecord] {
        existing().filter { $0.dismissed }.sorted { $0.start > $1.start }
    }

    /// Lays the lines of answers already given out again, in walking
    /// order, leaving the answers themselves alone.
    ///
    /// Shapes written before routes were laid out in walking order ran up a
    /// block, jumped back to where it started and ran up the next, so a
    /// confirmed route was drawn as a zigzag. What was confirmed is not in
    /// doubt and is not touched: only the line is written again.
    func keepRelined(_ lines: [(id: String, shape: [GeoCoordinate])]) {
        guard !lines.isEmpty else { return }
        let byID = Dictionary(existing().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var repaired = 0
        for line in lines {
            guard let record = byID[line.id], line.shape.count > 1 else { continue }
            let was = record.drawnShape() ?? []
            guard Self.differs(was, line.shape) else { continue }
            record.shape = try? JSONEncoder().encode(line.shape)
            repaired += 1
        }
        guard repaired > 0 else { return }
        store.save()
        store.log("gaps", "Drew \(repaired) of your route"
                  + (repaired == 1 ? "" : "s") + " the right way round", battery: nil)
    }

    private static func differs(_ a: [GeoCoordinate], _ b: [GeoCoordinate]) -> Bool {
        guard a.count == b.count else { return true }
        return zip(a, b).contains { Geo.distance($0, $1) > 0.5 }
    }

    /// How much walking you have added by hand, in metres.
    var yourMetres: Double {
        existing().filter { $0.isYours }.compactMap(\.metres).reduce(0, +)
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

import Foundation
import SwiftData
import ReachCore

/// A run of raw fixes, packed with `PointCodec`. One row per ~2 minutes of
/// moving instead of one row per fix.
@Model
final class PointBatch {
    var start: Date
    var end: Date
    var count: Int
    var payload: Data

    init(samples: [LocationSample]) {
        start = Date(timeIntervalSince1970: samples.first?.timestamp ?? 0)
        end = Date(timeIntervalSince1970: samples.last?.timestamp ?? 0)
        count = samples.count
        payload = PointCodec.encode(samples)
    }

    func samples() -> [LocationSample] {
        (try? PointCodec.decode(payload)) ?? []
    }
}

/// An H3 cell (resolution 11) the user has passed through.
@Model
final class ExploredCell {
    /// The H3 index, bit-cast to a signed integer because SwiftData has no UInt64.
    @Attribute(.unique) var cellID: Int64
    /// Separate passes through the cell, for the heatmap. See `CellVisitRule`.
    var passes: Int
    var firstVisited: Date
    var lastVisited: Date

    init(cell: H3Cell, date: Date) {
        cellID = Int64(bitPattern: cell)
        passes = 1
        firstVisited = date
        lastVisited = date
    }

    var cell: H3Cell { H3Cell(bitPattern: cellID) }
}

/// Recording diagnostics shown on the Recording tab: state changes, wakeups
/// and battery level. Pruned after two weeks.
@Model
final class RecorderLogEntry {
    var date: Date
    var kind: String
    var message: String
    /// 0...1, or nil when unknown (e.g. in the simulator).
    var battery: Double?

    init(date: Date = .now, kind: String, message: String, battery: Double?) {
        self.date = date
        self.kind = kind
        self.message = message
        self.battery = battery
    }
}

/// What was found out about one stretch where nothing was recorded.
///
/// Two separate things, kept apart on purpose. The **witness** is what
/// the phone remembered — steps, distance, what Core Motion called it —
/// and it is evidence: copied out of iOS before its seven days run out,
/// never changed afterwards. The **verdict** is what Reach made of that
/// evidence, and it is an opinion: it can be thrown away and worked out
/// again whenever the guessing gets better, because the witness survives.
///
/// Neither touches the recorded fixes. A gap stays a gap in the stored
/// track whatever is decided about it.
@Model
final class GapRecord {
    /// Start and end seconds, so re-reading the fixes finds the same gap.
    @Attribute(.unique) var id: String
    var start: Date
    var end: Date
    /// A JSON `GapWitness`. The evidence, and the whole reason this
    /// model had to exist before the walk was a week old.
    var witness: Data
    /// A `RouteGuess.Verdict`, or nil if nothing has been decided yet.
    var verdict: String?
    var reason: String?
    /// JSON `[[Int32]]`: one route when filled, several when unsure.
    var routes: Data?
    /// How long the filled route is, in metres. Nil unless filled.
    var metres: Double?
    var decidedAt: Date?
    /// Whether iOS actually answered, as opposed to refusing or failing.
    /// An empty witness stored as an answer is indistinguishable from a
    /// gap where nothing happened, and would never be asked about again.
    var answered: Bool = false
    var attempts: Int = 0
    /// The chosen route as plain coordinates, written when the verdict is
    /// decided. Kept so the map can draw a guessed route without opening
    /// the street network, which only the snapping is allowed to do and
    /// which costs tens of megabytes to map.
    var shape: Data?

    init(id: String, start: Date, end: Date, witness: Data) {
        self.id = id
        self.start = start
        self.end = end
        self.witness = witness
    }

    func reading() -> GapWitness? {
        try? JSONDecoder().decode(GapWitness.self, from: witness)
    }

    /// The guessed route as stretches of street, trimmed to the gap and
    /// ready to be drawn and counted. Worked out when the verdict is, so
    /// that drawing needs no street network.
    var stretches: Data?

    /// Whether this record holds evidence worth keeping, whatever the
    /// `answered` flag says. Records written before that flag existed
    /// default to false and must not be mistaken for failures: what they
    /// actually contain is the only thing that can be trusted.
    var holdsEvidence: Bool {
        guard let reading = reading() else { return false }
        return reading.steps != nil || reading.metres != nil || !reading.spells.isEmpty
    }

    /// The stretches to draw and count, if there are any.
    func drawnStretches() -> [SnapEngine.StoredRun] {
        guard let stretches else { return [] }
        return (try? JSONDecoder().decode([SnapEngine.StoredRun].self, from: stretches)) ?? []
    }

    /// The line to draw, if there is one.
    func drawnShape() -> [GeoCoordinate]? {
        guard let shape else { return nil }
        return try? JSONDecoder().decode([GeoCoordinate].self, from: shape)
    }

    func guessedRoutes() -> [[Int32]] {
        guard let routes else { return [] }
        return (try? JSONDecoder().decode([[Int32]].self, from: routes)) ?? []
    }

    /// Throws the opinion away and keeps the evidence, so it can be
    /// decided again by a better guesser.
    ///
    /// An answer somebody gave is not an opinion and is not thrown away.
    /// The guesser can be rebuilt a hundred times; what the person who
    /// walked there told us stands.
    func forgetTheVerdict() {
        verdict = nil
        reason = nil
        routes = nil
        metres = nil
        decidedAt = nil
    }

    // MARK: What you said about it

    /// A route you confirmed or drew, as JSON `[Int32]` of streets.
    ///
    /// Separate from `routes`, which is what the guesser offered. This is
    /// the answer, and it is the only thing here that counts towards
    /// anything.
    var chosen: Data?
    /// When you answered. Nil means you have not.
    var confirmedAt: Date?
    /// Whether you drew it rather than picked one of the offers.
    var drawnByHand: Bool = false
    /// You said you did not walk this, so stop asking.
    var dismissed: Bool = false
    /// You said not now. Asked again, but after everything unanswered.
    var postponedAt: Date?

    /// Whether this gap is yours rather than the guesser's.
    var isYours: Bool { confirmedAt != nil }

    /// Whether this gap is still worth putting in front of you.
    var isWaitingOnYou: Bool { confirmedAt == nil && !dismissed }

    var chosenRoute: [Int32] {
        guard let chosen else { return [] }
        return (try? JSONDecoder().decode([Int32].self, from: chosen)) ?? []
    }

    /// Takes the answer back, leaving the question. The evidence and the
    /// offers are untouched, so it can be asked again at once.
    func undoYourAnswer() {
        chosen = nil
        confirmedAt = nil
        drawnByHand = false
        dismissed = false
        postponedAt = nil
        shape = nil
        stretches = nil
        metres = nil
    }
}


/// What Core Motion said somebody was doing, kept so that it outlives
/// iOS's own memory of it.
///
/// Core Motion keeps about a week and then the answer is gone for good.
/// The map is rebuilt from the fixes whenever the rules change, and a
/// rebuild that cannot tell a drive from a walk lights the motorway
/// again — so the evidence has to be here, not borrowed from iOS each
/// time. Written once, never revised: a spell is a measurement.
@Model
final class MotionSpellRecord {
    /// Start time and kind together, so the same spell is never stored
    /// twice when the history is read again.
    @Attribute(.unique) var id: String
    var start: Date
    var seconds: Double
    var kind: String
    /// How sure Core Motion was, as it reported it. Low-confidence spells
    /// are kept but are not acted on.
    var confident: Bool
    /// How many steps the pedometer counted over this spell, or -1 if it
    /// has not answered about it yet.
    ///
    /// iOS forgets the step count after about a week, the same as the
    /// activity history, and the step count is what separates a real short
    /// walk between two rides from a phone calling slow traffic "walking".
    /// So it is copied out and kept here, against the spell it belongs to —
    /// which is also exactly the span the judge reasons about.
    ///
    /// -1 rather than 0 because "nobody asked" and "nobody moved" are
    /// different findings, and a query that failed must never be written
    /// down as the second. Existing records default to -1 and are asked
    /// about on the next launch while iOS can still answer.
    var steps: Int = -1

    init(start: Date, seconds: Double, kind: MotionKind, confident: Bool) {
        self.id = "\(Int(start.timeIntervalSince1970.rounded()))-\(kind.rawValue)"
        self.start = start
        self.seconds = seconds
        self.kind = kind.rawValue
        self.confident = confident
    }

    var spell: GapWitness.Spell? {
        guard let motion = MotionKind(rawValue: kind) else { return nil }
        return GapWitness.Spell(kind: motion,
                                start: start.timeIntervalSince1970,
                                seconds: seconds)
    }
}

/// How far the activity history has been read, so a back-fill does not
/// start from scratch every launch.
@Model
final class MotionHistoryMark {
    @Attribute(.unique) var id: String
    /// The earliest moment asked about, and the latest.
    var earliest: Date
    var latest: Date
    /// When a read last failed, so it can be tried again.
    var lastFailure: Date?

    init(earliest: Date, latest: Date) {
        self.id = "motion-history"
        self.earliest = earliest
        self.latest = latest
    }
}

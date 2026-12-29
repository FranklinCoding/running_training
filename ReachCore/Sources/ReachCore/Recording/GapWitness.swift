import Foundation

/// What the phone remembers about a stretch where no fix was recorded.
///
/// Core Motion keeps a pedometer and an activity history for about seven
/// days whether anybody asks or not. When GPS fails, that history is the
/// only surviving evidence of where somebody went — so it is copied into
/// the app's own storage before iOS throws it away, and kept whether or
/// not anything is ever guessed from it.
public struct GapWitness: Codable, Sendable, Equatable {
    /// One run of a single activity, as Core Motion recorded it.
    public struct Spell: Codable, Sendable, Equatable {
        public var kind: MotionKind
        public var start: Double
        public var seconds: Double

        public init(kind: MotionKind, start: Double, seconds: Double) {
            self.kind = kind
            self.start = start
            self.seconds = seconds
        }
    }

    public var start: Double
    public var end: Double
    /// Steps counted by the pedometer across the gap.
    public var steps: Int?
    /// The pedometer's own distance estimate, in metres. Independent of
    /// the street network and of GPS, which is what makes it useful.
    public var metres: Double?
    public var floorsUp: Int?
    public var floorsDown: Int?
    public var spells: [Spell]
    /// True when Core Motion was asked and had nothing, as opposed to not
    /// having been asked yet. Stops a gap being queried again forever.
    public var asked: Bool

    public init(start: Double, end: Double, steps: Int? = nil, metres: Double? = nil,
                floorsUp: Int? = nil, floorsDown: Int? = nil,
                spells: [Spell] = [], asked: Bool = true) {
        self.start = start
        self.end = end
        self.steps = steps
        self.metres = metres
        self.floorsUp = floorsUp
        self.floorsDown = floorsDown
        self.spells = spells
        self.asked = asked
    }

    public var seconds: Double { max(0, end - start) }

    /// How long was spent in each kind of movement.
    public func seconds(of kind: MotionKind) -> Double {
        spells.filter { $0.kind == kind }.reduce(0) { $0 + $1.seconds }
    }

    /// The activity that took up most of the gap.
    public var mainly: MotionKind {
        var totals: [MotionKind: Double] = [:]
        for spell in spells { totals[spell.kind, default: 0] += spell.seconds }
        return totals.max { $0.value < $1.value }?.key ?? .unknown
    }

    /// Any sign at all of a vehicle. Deliberately not "mainly": two
    /// minutes of a bus in the middle of a walk is still a bus, and a
    /// route guessed over it would be a street nobody walked.
    public var touchedAVehicle: Bool {
        spells.contains { ($0.kind == .automotive || $0.kind == .cycling) && $0.seconds >= 20 }
    }

    /// Metres per step, when both are known. About 0.7 m for a walk; far
    /// more means the steps did not carry you the distance, which is how
    /// a vehicle looks to a pedometer.
    public var stride: Double? {
        guard let steps, let metres, steps > 10 else { return nil }
        return metres / Double(steps)
    }
}

/// A stretch of a walk where nothing was recorded.
public struct Gap: Equatable, Sendable {
    /// The last fix before the silence, and the first one after it.
    public var before: LocationSample
    public var after: LocationSample

    public init(before: LocationSample, after: LocationSample) {
        self.before = before
        self.after = after
    }

    public var start: Double { before.timestamp }
    public var end: Double { after.timestamp }
    public var seconds: Double { max(0, end - start) }
    /// Straight-line distance across the gap. A route has to be at least
    /// this long, and sensible routes are rarely more than twice it.
    public var crow: Double { Geo.distance(before.coordinate, after.coordinate) }

    /// A name that survives the fixes being re-read, so a gap can be
    /// matched to what was stored about it. Whole seconds, because the
    /// stored timestamps are exact and re-reading them is lossless.
    public var id: String {
        "\(Int(start.rounded()))-\(Int(end.rounded()))"
    }
}

public enum GapFinder {
    /// Gaps worth looking at: long enough to have lost something, short
    /// enough that guessing is not fantasy.
    public struct Limits: Sendable {
        /// Below this, the thinning explains it and nothing is missing.
        public var shortest: Double = 60
        /// Above this, too much could have happened — unless the phone's
        /// own history says how much of it was spent walking.
        ///
        /// A long stop with a short walk inside it is the case this used
        /// to throw away: three hours in one place, GPS off, and a walk of
        /// two blocks somewhere in the middle. By length alone that gap is
        /// hopeless; by what Core Motion remembers it is eleven minutes of
        /// walking inside three hours of sitting, and the eleven minutes
        /// are the part worth looking at.
        public var longest: Double = 2400
        /// How long a gap may be when the pedometer and the activity
        /// history can say how much of it was walked. The gap itself is
        /// no longer the thing being judged; the walking inside it is.
        public var longestWithEvidence: Double = 6 * 3600
        /// Of that, this much walking at most. Beyond it the walk is long
        /// enough to have gone anywhere.
        public var mostWalking: Double = 2400
        /// Further apart than this and no plausible walk joins them.
        public var furthest: Double = 5000

        public init() {}
    }

    /// Finds the silences in a run of recorded fixes.
    ///
    /// Takes the fixes as stored, so it sees exactly what the map sees.
    public static func gaps(in samples: [LocationSample],
                            limits: Limits = .init()) -> [Gap] {
        let ordered = samples.sorted { $0.timestamp < $1.timestamp }
        var found: [Gap] = []
        for (before, after) in zip(ordered, ordered.dropFirst()) {
            let gap = Gap(before: before, after: after)
            guard gap.seconds >= limits.shortest, gap.seconds <= limits.longest else { continue }
            guard gap.crow <= limits.furthest else { continue }
            found.append(gap)
        }
        return found
    }

    /// Finds the silences, judging the long ones by how much of them was
    /// spent walking rather than by how long they are.
    ///
    /// The spells come from the stored activity history. Where there are
    /// none for a long gap it stays rejected, because then there really is
    /// no way to know what happened in it.
    public static func gaps(in samples: [LocationSample],
                            spells: [GapWitness.Spell],
                            limits: Limits = .init()) -> [Gap] {
        let ordered = samples.sorted { $0.timestamp < $1.timestamp }
        var found: [Gap] = []
        for (before, after) in zip(ordered, ordered.dropFirst()) {
            let gap = Gap(before: before, after: after)
            guard gap.seconds >= limits.shortest else { continue }
            guard gap.crow <= limits.furthest else { continue }
            if gap.seconds <= limits.longest {
                found.append(gap)
                continue
            }
            guard gap.seconds <= limits.longestWithEvidence else { continue }
            // How much of this silence the phone says was spent on foot,
            // and whether any of it was a ride. A ride inside the gap is
            // its own matter and is never guessed at.
            let inside = spells.filter { $0.start + $0.seconds > gap.start
                                         && $0.start < gap.end }
            guard !inside.isEmpty else { continue }
            let walked = inside.filter { $0.kind == .walking || $0.kind == .running }
                .reduce(0.0) { $0 + $1.seconds }
            let rode = inside.filter { $0.kind == .automotive || $0.kind == .cycling }
                .reduce(0.0) { $0 + $1.seconds }
            guard walked >= limits.shortest, walked <= limits.mostWalking else { continue }
            guard rode < 20 else { continue }
            found.append(gap)
        }
        return found
    }
}

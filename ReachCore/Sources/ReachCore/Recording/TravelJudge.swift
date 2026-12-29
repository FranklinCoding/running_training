import Foundation

/// Decides which parts of a day were spent on foot.
///
/// The map is a record of where somebody has walked. A bus down an avenue
/// lights the whole avenue; a drive out of the city lights a motorway. So
/// riding has to be told from walking before any of it reaches the fog,
/// the streets, the blocks, the percentages, the mileage, the hexagon
/// count, what is new today, or the gap filling.
///
/// Every fix is still kept exactly as recorded. This decides what counts,
/// not what is stored, and it can be run again whenever the rules improve.
public struct TravelJudge: Sendable {
    public struct Configuration: Sendable {
        /// A spell of "walking" shorter than this, with riding either
        /// side of it, is noise rather than a walk.
        ///
        /// Core Motion reports a minute of "on foot" in the middle of a
        /// car journey often enough — at a long light, over rough road —
        /// and a minute of that painted a street nobody had set foot on.
        public var shortestOnFootInsideARide: Double = 150
        /// A stop this long between two stretches of riding is still the
        /// ride: traffic, a light, a passenger getting out.
        public var trafficStop: Double = 420
        /// Metres a second that, held for `sustainedFor`, means a vehicle
        /// even without Core Motion. About 13 mph: faster than anybody
        /// runs for a minute, slower than traffic.
        public var ridingSpeed: Double = 6
        /// How long that speed has to hold. One fix reporting 20 m/s is a
        /// bad fix, and acting on it would erase a walk.
        public var sustainedFor: Double = 60
        /// Dropped either side of a change between riding and walking.
        /// The exact moment of getting out of a car is not knowable from
        /// this evidence, and a guess at it draws a line across a car park.
        public var blurAtTheEdges: Double = 25
        /// A walk has to last this long to be worth drawing at all.
        public var shortestWalk: Double = 45

        public init() {}
    }

    public var configuration: Configuration

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// What a stretch of time was spent doing.
    public enum Travel: String, Sendable, Equatable {
        case onFoot, riding
        /// Not known well enough to say. Nothing is drawn or counted for
        /// these: the rule is that an unclear stretch shows nothing until
        /// there is more evidence, rather than showing a guess.
        case unclear
    }

    public struct Stretch: Sendable, Equatable {
        public var travel: Travel
        public var start: Double
        public var end: Double
        public var seconds: Double { max(0, end - start) }

        public init(travel: Travel, start: Double, end: Double) {
            self.travel = travel
            self.start = start
            self.end = end
        }
    }

    // MARK: Reading Core Motion

    /// Core Motion's own account of the day, tidied.
    ///
    /// Done in this order on purpose: fold the traffic stops into the
    /// rides first, then throw out the brief "on foot" spells that a ride
    /// produces, then join what is left. Doing it the other way round
    /// leaves a stop splitting a ride in two, and then the short walk
    /// between the halves has riding on only one side and survives.
    public func readWhatMotionSaid(_ spells: [GapWitness.Spell]) -> [Stretch] {
        let ordered = spells.sorted { $0.start < $1.start }
            .filter { $0.seconds > 0 }
            .map { Stretch(travel: travel(of: $0.kind), start: $0.start,
                           end: $0.start + $0.seconds) }
        guard !ordered.isEmpty else { return [] }
        var stretches = foldTrafficStopsIntoRides(ordered)
        stretches = dropBriefWalksInsideRides(stretches)
        return join(stretches)
    }

    private func travel(of kind: MotionKind) -> Travel {
        switch kind {
        case .walking, .running: return .onFoot
        case .automotive, .cycling: return .riding
        // Standing still is not travel of either sort. Which it belongs
        // to depends on what surrounds it, and that is decided below.
        case .stationary, .unknown: return .unclear
        }
    }

    private func foldTrafficStopsIntoRides(_ stretches: [Stretch]) -> [Stretch] {
        var result = stretches
        for index in 1..<max(1, result.count - 1) where index + 1 < result.count {
            guard result[index].travel == .unclear,
                  result[index].seconds <= configuration.trafficStop,
                  result[index - 1].travel == .riding,
                  result[index + 1].travel == .riding else { continue }
            result[index].travel = .riding
        }
        return result
    }

    private func dropBriefWalksInsideRides(_ stretches: [Stretch]) -> [Stretch] {
        var result = stretches
        for index in 1..<max(1, result.count - 1) where index + 1 < result.count {
            guard result[index].travel == .onFoot,
                  result[index].seconds < configuration.shortestOnFootInsideARide,
                  result[index - 1].travel == .riding,
                  result[index + 1].travel == .riding else { continue }
            result[index].travel = .riding
        }
        return result
    }

    private func join(_ stretches: [Stretch]) -> [Stretch] {
        var joined: [Stretch] = []
        for stretch in stretches {
            if var last = joined.last, last.travel == stretch.travel,
               stretch.start - last.end <= 1 {
                last.end = max(last.end, stretch.end)
                joined[joined.count - 1] = last
            } else {
                joined.append(stretch)
            }
        }
        return joined
    }

    // MARK: The backup, when Core Motion has nothing to say

    /// Stretches of sustained speed that mean a vehicle.
    ///
    /// Only used where Core Motion is silent — an old walk recorded before
    /// the activity history was kept, or a phone with the permission
    /// refused. Speed from GPS is noisy, so it has to hold for a minute
    /// before it counts for anything.
    public func readSustainedSpeed(_ samples: [LocationSample]) -> [Stretch] {
        guard samples.count > 1 else { return [] }
        var fast: [Stretch] = []
        var runStart: Double?
        var previous: LocationSample?

        for sample in samples {
            let speed = speedAt(sample, after: previous)
            previous = sample
            if let speed, speed >= configuration.ridingSpeed {
                if runStart == nil { runStart = sample.timestamp }
            } else if let began = runStart {
                if sample.timestamp - began >= configuration.sustainedFor {
                    fast.append(Stretch(travel: .riding, start: began, end: sample.timestamp))
                }
                runStart = nil
            }
        }
        if let began = runStart, let last = samples.last,
           last.timestamp - began >= configuration.sustainedFor {
            fast.append(Stretch(travel: .riding, start: began, end: last.timestamp))
        }
        return fast
    }

    /// The speed to judge by: the phone's own if it gave one, otherwise
    /// worked out from the distance covered. A reported speed of -1 means
    /// it does not know, which is not the same as standing still.
    private func speedAt(_ sample: LocationSample, after previous: LocationSample?) -> Double? {
        if sample.speed >= 0 { return sample.speed }
        guard let previous else { return nil }
        let seconds = sample.timestamp - previous.timestamp
        guard seconds > 0, seconds < 120 else { return nil }
        return Geo.distance(previous.coordinate, sample.coordinate) / seconds
    }

    // MARK: Putting it together

    /// The day, divided into riding, walking, and not knowing.
    public func judge(_ samples: [LocationSample],
                      spells: [GapWitness.Spell]) -> [Stretch] {
        guard let first = samples.first, let last = samples.last else { return [] }
        let told = readWhatMotionSaid(spells)
        var rides = told.filter { $0.travel == .riding }
        let walks = told.filter { $0.travel == .onFoot }

        // Where Core Motion said nothing at all, speed stands in. Where it
        // did speak, it is believed: it knows things GPS cannot, and a
        // bus in traffic looks exactly like walking by speed alone.
        for fast in readSustainedSpeed(samples) {
            let covered = told.contains { $0.start < fast.end && $0.end > fast.start }
            if !covered { rides.append(fast) }
        }
        rides.sort { $0.start < $1.start }

        var result: [Stretch] = []
        var at = first.timestamp
        let finish = last.timestamp
        for ride in rides where ride.end > at {
            let from = max(ride.start, at)
            if from > at { result.append(Stretch(travel: .unclear, start: at, end: from)) }
            result.append(Stretch(travel: .riding, start: from, end: min(ride.end, finish)))
            at = min(ride.end, finish)
        }
        if at < finish { result.append(Stretch(travel: .unclear, start: at, end: finish)) }

        // Anything Core Motion called walking, inside a stretch nobody has
        // claimed, is walking.
        result = mark(walks, as: .onFoot, in: result)

        // Where Core Motion never spoke at all, walking is the answer.
        //
        // This distinction decides what happens to every walk recorded
        // before the activity history was kept — which is all of them.
        // "Core Motion said nothing" and "there is no Core Motion for this
        // time" look alike in the data and are not alike at all: the first
        // is a phone reporting that it could not tell, which is a reason to
        // show nothing, and the second is a question nobody asked, which
        // is no reason to throw a year of walking off the map. Outside the
        // hours Core Motion covers, sustained speed has already taken the
        // rides out, and what is left is somebody walking.
        let covered = told.map { ($0.start, $0.end) }
        result = result.map { stretch in
            guard stretch.travel == .unclear else { return stretch }
            let anyoneAsked = covered.contains { $0.0 < stretch.end && $0.1 > stretch.start }
            guard !anyoneAsked else { return stretch }
            var known = stretch
            known.travel = .onFoot
            return known
        }
        return join(result.filter { $0.seconds > 0 })
    }

    private func mark(_ known: [Stretch], as travel: Travel,
                      in stretches: [Stretch]) -> [Stretch] {
        var result: [Stretch] = []
        for stretch in stretches {
            guard stretch.travel == .unclear else {
                result.append(stretch)
                continue
            }
            var at = stretch.start
            for piece in known.sorted(by: { $0.start < $1.start })
            where piece.end > stretch.start && piece.start < stretch.end {
                let from = max(piece.start, at)
                if from > at { result.append(Stretch(travel: .unclear, start: at, end: from)) }
                result.append(Stretch(travel: travel, start: from,
                                      end: min(piece.end, stretch.end)))
                at = min(piece.end, stretch.end)
            }
            if at < stretch.end {
                result.append(Stretch(travel: .unclear, start: at, end: stretch.end))
            }
        }
        return result
    }

    /// The fixes that count towards the map: the ones taken while on
    /// foot, grouped so that a ride between two walks is a break and not
    /// a line across the city.
    ///
    /// A stretch nobody could classify contributes nothing. That is the
    /// decision: show nothing until there is evidence, rather than paint a
    /// street on the strength of not knowing.
    public func walks(in samples: [LocationSample],
                      spells: [GapWitness.Spell]) -> [[LocationSample]] {
        let stretches = judge(samples, spells: spells)
        guard !stretches.isEmpty else { return [] }
        var outings: [[LocationSample]] = []
        for stretch in stretches where stretch.travel == .onFoot {
            // The moment of getting out of a vehicle is not knowable from
            // this evidence, so the edges are left out rather than guessed
            // at — otherwise a walk begins with a line across a car park.
            let from = stretch.start + configuration.blurAtTheEdges
            let to = stretch.end - configuration.blurAtTheEdges
            guard to - from >= configuration.shortestWalk else { continue }
            let piece = samples.filter { $0.timestamp >= from && $0.timestamp <= to }
            if piece.count > 1 { outings.append(piece) }
        }
        return outings
    }
}

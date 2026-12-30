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
        /// A silence this long ends one group of fixes and starts the next.
        ///
        /// Underground there are no fixes at all. What there is instead is a
        /// group of them at one station and another group at the next, and
        /// the ride is the silence between.
        public var quietFor: Double = 25
        /// The shortest move between two groups worth calling travel.
        ///
        /// A wild fix can land a couple of hundred metres away without
        /// anybody going anywhere, so a jump has to be bigger than the
        /// error it could be made of before it means anything.
        public var jumpAtLeast: Double = 300
        /// How long the fixes may come back for between two such moves and
        /// still be a station rather than a stop.
        public var stationStop: Double = 180
        /// Dropped either side of a change between riding and walking.
        /// The exact moment of getting out of a car is not knowable from
        /// this evidence, and a guess at it draws a line across a car park.
        public var blurAtTheEdges: Double = 25
        /// How long somebody may stand still in the middle of a walk and
        /// still be on that walk. Crossings, shop windows, waiting for
        /// somebody: all of it is the walk.
        public var pauseInAWalk: Double = 1200
        /// The slowest and fastest a person walks, for reading a short
        /// spell's own fixes.
        public var walkingPace: ClosedRange<Double> = 0.4...2.6
        /// How far somebody must actually have moved for a brief spell
        /// between two rides to be a walk rather than a stop in traffic.
        public var shortWalkGoesAtLeast: Double = 40
        /// Steps per second that mean somebody is on their feet.
        public var walkingCadence: Double = 1.0
        /// A walk has to last this long to be worth drawing at all.
        public var shortestWalk: Double = 45

        public init() {}
    }

    public var configuration: Configuration

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// What a stretch of time was spent doing.
    /// Steps counted over a window, when the pedometer can say.
    public struct Steps: Sendable, Equatable {
        public var start: Double
        public var end: Double
        public var steps: Int

        public init(start: Double, end: Double, steps: Int) {
            self.start = start
            self.end = end
            self.steps = steps
        }
    }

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
    public func readWhatMotionSaid(_ spells: [GapWitness.Spell],
                                   samples: [LocationSample] = [],
                                   steps: [Steps] = []) -> [Stretch] {
        // A spell with no duration is one that had not finished when it
        // was written down, and the newest of those is still running. It
        // is the most recent thing the phone knew — usually the walk in
        // progress, or the drive the app was killed in the middle of — and
        // dropping it for having no length took exactly that off the map.
        // It runs as far as the fixes go and not one second further, so
        // nothing is claimed about time nobody observed.
        let sorted = spells.sorted { $0.start < $1.start }
        let lastFix = samples.last?.timestamp
        var ordered: [Stretch] = []
        for (index, spell) in sorted.enumerated() {
            var end = spell.start + spell.seconds
            if spell.seconds <= 0 {
                guard index == sorted.count - 1, let lastFix, lastFix > spell.start else { continue }
                end = lastFix
            }
            ordered.append(Stretch(travel: travel(of: spell.kind), start: spell.start, end: end))
        }
        // An unfinished spell cannot reach past one that starts after it.
        for index in ordered.indices.dropLast() where ordered[index].end > ordered[index + 1].start {
            ordered[index].end = ordered[index + 1].start
        }
        ordered = ordered.filter { $0.end > $0.start }
        guard !ordered.isEmpty else { return [] }
        // One stop can arrive as several records. Core Motion reports a
        // change at a time, and it changes its mind about what standing
        // still is called: "stationary", then "unknown", then "stationary"
        // again, all within one wait at a crossing. Each of those is
        // unclear, and each has walking on only one side of it, so neither
        // fold below could see a stop at all — and a stop long enough to
        // break a walk in two was then split into pieces short enough that
        // every one of them looked harmless. They are run together first,
        // and the limits below are then applied to the whole wait.
        var stretches = mergeNeighbours(ordered)
        stretches = foldTrafficStopsIntoRides(stretches)
        // Folding a stop into the ride on either side of it can leave two
        // rides with a third between them, so the blocks are run together
        // again before the next fold reads the sides of anything.
        stretches = mergeNeighbours(stretches)
        stretches = foldPausesIntoWalks(stretches)
        stretches = mergeNeighbours(stretches)
        stretches = dropBriefWalksInsideRides(stretches, samples: samples, steps: steps)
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

    /// Runs consecutive records of the same kind together.
    ///
    /// Only where they actually touch. A gap between two records is time
    /// nobody observed, and closing it here would be claiming the phone
    /// stood still through hours it was switched off for.
    private func mergeNeighbours(_ stretches: [Stretch]) -> [Stretch] {
        var result: [Stretch] = []
        for stretch in stretches {
            if var last = result.last, last.travel == stretch.travel,
               stretch.start <= last.end {
                last.end = max(last.end, stretch.end)
                result[result.count - 1] = last
            } else {
                result.append(stretch)
            }
        }
        return result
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

    /// Standing still with walking either side of it is part of the walk.
    ///
    /// Without this a walk is only ever the moving seconds of itself. Stop
    /// for twenty seconds at each crossing and the walk arrives as a row of
    /// fragments with a hole at every corner, and since each fragment then
    /// loses its edges to trimming, a walk of ordinary city blocks can be
    /// erased completely. It is also what keeps the fixes a rest holds on
    /// to: bridging writes them precisely so the two halves join, and
    /// calling the middle unclear would throw them away again.
    private func foldPausesIntoWalks(_ stretches: [Stretch]) -> [Stretch] {
        var result = stretches
        for index in 1..<max(1, result.count - 1) where index + 1 < result.count {
            guard result[index].travel == .unclear,
                  result[index].seconds <= configuration.pauseInAWalk,
                  result[index - 1].travel == .onFoot,
                  result[index + 1].travel == .onFoot else { continue }
            result[index].travel = .onFoot
        }
        return result
    }

    /// A short spell of walking between two rides, judged on its own
    /// evidence rather than on its length.
    ///
    /// Dropping every brief on-foot spell inside a ride was wrong in both
    /// directions. It threw away the two minutes between a bus and a train,
    /// which is a real walk on a real street; and it offered nothing better
    /// than a guess about the false minute of "walking" that a phone
    /// reports in slow traffic. Length cannot separate those, because they
    /// are the same length. What separates them is whether anybody moved:
    /// a walk covers ground at a walking pace and takes steps to do it,
    /// while a car at a light covers nothing and a car in motion covers it
    /// far too fast.
    ///
    /// Where the evidence does not say, the answer is `unclear`, which
    /// shows nothing and claims nothing — not `riding`, which was the old
    /// behaviour and quietly asserted the opposite.
    private func dropBriefWalksInsideRides(_ stretches: [Stretch],
                                           samples: [LocationSample],
                                           steps: [Steps]) -> [Stretch] {
        var result = stretches
        for index in 1..<max(1, result.count - 1) where index + 1 < result.count {
            guard result[index].travel == .onFoot,
                  result[index].seconds < configuration.shortestOnFootInsideARide,
                  result[index - 1].travel == .riding,
                  result[index + 1].travel == .riding else { continue }
            result[index].travel = didSomebodyWalk(result[index], samples: samples, steps: steps)
        }
        return result
    }

    private func didSomebodyWalk(_ stretch: Stretch, samples: [LocationSample],
                                 steps: [Steps]) -> Travel {
        let inside = samples.filter { $0.timestamp >= stretch.start && $0.timestamp <= stretch.end }

        // The pedometer is the plainest evidence there is: it counts the
        // steps somebody took, and a passenger takes none.
        let counted = steps.filter { $0.start < stretch.end && $0.end > stretch.start }
        if !counted.isEmpty {
            let taken = counted.reduce(0) { $0 + $1.steps }
            let over = counted.reduce(0.0) { $0 + max(0, min($1.end, stretch.end) - max($1.start, stretch.start)) }
            if over > 0 {
                let cadence = Double(taken) / over
                if cadence >= configuration.walkingCadence { return .onFoot }
                // Riding is not claimed on a quiet pedometer alone, because
                // a phone on a table counts nothing either.
                if cadence < configuration.walkingCadence / 3 { return .unclear }
            }
        }

        guard inside.count >= 2 else { return .unclear }
        var travelled = 0.0
        for (a, b) in zip(inside, inside.dropFirst()) {
            travelled += Geo.distance(a.coordinate, b.coordinate)
        }
        let seconds = max(1, inside[inside.count - 1].timestamp - inside[0].timestamp)
        let pace = travelled / seconds

        // Far too fast for feet: a vehicle, whatever the phone called it.
        if pace >= configuration.ridingSpeed { return .riding }
        // Walking pace, over enough ground to be somewhere else afterwards.
        if configuration.walkingPace.contains(pace),
           travelled >= configuration.shortWalkGoesAtLeast {
            return .onFoot
        }
        return .unclear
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

    // MARK: Travel the fixes prove, whatever the phone called it

    /// Rides read from where the fixes went, not from what the phone said
    /// somebody was doing.
    ///
    /// This is the subway, and nothing else in here could see it. On a
    /// thirty-four minute ride Core Motion never settled on anything
    /// confident — the phone stayed in its walking profile the whole way —
    /// and when it did speak it said walking, which `judge` believes over
    /// speed because a bus in traffic looks exactly like walking by speed
    /// alone. Underground there is no speed to read either: there are no
    /// fixes at all, only a group of them at one station and another group
    /// at the next.
    ///
    /// So the evidence is the move between the groups. Nobody walks eight
    /// hundred metres in a minute. That is not an opinion about what
    /// somebody was doing, which is what Core Motion offers; it is a
    /// distance and a time, and it rules walking out. Three things keep it
    /// honest: the move has to be further than the error it could be made
    /// of, faster than anybody walks, and bigger than the accuracy the
    /// phone claimed at both ends.
    public func readImpossibleJumps(_ samples: [LocationSample]) -> [Stretch] {
        let usable = samples.filter { $0.horizontalAccuracy >= 0 }
            .sorted { $0.timestamp < $1.timestamp }
        guard usable.count > 1 else { return [] }

        // Group the fixes, splitting wherever they stopped arriving.
        var groups: [[LocationSample]] = []
        var current: [LocationSample] = [usable[0]]
        for sample in usable.dropFirst() {
            if sample.timestamp - (current.last?.timestamp ?? sample.timestamp)
                >= configuration.quietFor {
                groups.append(current)
                current = []
            }
            current.append(sample)
        }
        groups.append(current)
        guard groups.count > 1 else { return [] }

        var rides: [Stretch] = []
        for (before, after) in zip(groups, groups.dropFirst()) {
            guard let from = before.last, let to = after.first else { continue }
            let seconds = to.timestamp - from.timestamp
            guard seconds > 0 else { continue }
            let metres = Geo.distance(from.coordinate, to.coordinate)
            guard metres >= configuration.jumpAtLeast else { continue }
            guard metres / seconds > configuration.ridingSpeed else { continue }
            // A five-hundred-metre move between two fixes that each claimed
            // a hundred metres of doubt is a move; between two that claimed
            // three hundred it is the doubt.
            guard metres > (from.horizontalAccuracy + to.horizontalAccuracy) * 2 else { continue }
            rides.append(Stretch(travel: .riding, start: from.timestamp, end: to.timestamp))
        }
        guard !rides.isEmpty else { return [] }

        // The fixes that came back at the station in between belong to the
        // ride, not to a walk. Left out, the platform is drawn — and on a
        // ride of several stops it is drawn at every one of them.
        var joined = [rides[0]]
        for ride in rides.dropFirst() {
            var last = joined[joined.count - 1]
            let between = ride.start - last.end
            let group = usable.filter { $0.timestamp >= last.end && $0.timestamp <= ride.start }
            var moved = 0.0
            for (a, b) in zip(group, group.dropFirst()) {
                moved += Geo.distance(a.coordinate, b.coordinate)
            }
            if between <= configuration.stationStop,
               moved <= configuration.shortestOnFootInsideARide {
                last.end = ride.end
                joined[joined.count - 1] = last
            } else {
                joined.append(ride)
            }
        }
        return joined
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
                      spells: [GapWitness.Spell],
                      steps: [Steps] = []) -> [Stretch] {
        guard let first = samples.first, let last = samples.last else { return [] }
        let told = readWhatMotionSaid(spells, samples: samples, steps: steps)
        var rides = told.filter { $0.travel == .riding }
        let walks = told.filter { $0.travel == .onFoot }

        // Where Core Motion said nothing at all, speed stands in. Where it
        // did speak, it is believed: it knows things GPS cannot, and a
        // bus in traffic looks exactly like walking by speed alone.
        for fast in readSustainedSpeed(samples) {
            let covered = told.contains { $0.start < fast.end && $0.end > fast.start }
            if !covered { rides.append(fast) }
        }
        // A move nobody could have walked is not an opinion to be weighed
        // against Core Motion's, so this one is added whatever the phone
        // said. On the subway the phone says walking, or says nothing
        // confidently for half an hour, and either way the fixes show a
        // mile covered between one group and the next.
        rides.append(contentsOf: readImpossibleJumps(samples))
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
                      spells: [GapWitness.Spell],
                      steps: [Steps] = []) -> [[LocationSample]] {
        let stretches = judge(samples, spells: spells, steps: steps)
        guard !stretches.isEmpty else { return [] }
        var outings: [[LocationSample]] = []
        for (index, stretch) in stretches.enumerated() where stretch.travel == .onFoot {
            // Only a boundary with a ride is uncertain. The moment of
            // getting out of a vehicle is not knowable from this evidence,
            // so those seconds are dropped rather than guessed at —
            // otherwise a walk begins with a line across a car park.
            //
            // Every other boundary is trimmed for no reason, and trimming
            // it costs real walking: a rest either side, or the start and
            // end of the recording itself, are moments the fixes describe
            // perfectly well. Cutting fifty seconds from each of those was
            // enough to erase short walks outright.
            let rideBefore = index > 0 && stretches[index - 1].travel == .riding
            let rideAfter = index + 1 < stretches.count
                && stretches[index + 1].travel == .riding
            let from = stretch.start + (rideBefore ? configuration.blurAtTheEdges : 0)
            let to = stretch.end - (rideAfter ? configuration.blurAtTheEdges : 0)
            guard to > from else { continue }
            // A length floor only makes sense where something was cut off.
            // Elsewhere a short walk is simply a short walk.
            if rideBefore || rideAfter {
                guard to - from >= configuration.shortestWalk else { continue }
            }
            let piece = samples.filter { $0.timestamp >= from && $0.timestamp <= to }
            if piece.count > 1 { outings.append(piece) }
        }
        return outings
    }
}

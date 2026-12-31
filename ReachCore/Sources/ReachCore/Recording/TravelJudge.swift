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
        ///
        /// A quarter of an hour, because trains are held: at a station, in
        /// a tunnel, behind another train. A held train looks exactly like
        /// the end of a ride, and cutting the ride there leaves the second
        /// half to be judged on its own, where a hop or two is not enough
        /// evidence — which drew the station the train was held at as a
        /// stretch of walked street. Ten minutes was not enough: a train
        /// held ten minutes stands with the doors open rather longer, and
        /// what is measured here is the whole time the fixes came back for.
        public var stationStop: Double = 900
        /// How far somebody may end up from where the fixes picked up, and
        /// still have been at a station rather than out walking.
        ///
        /// This is metres, and it is measured as where they ended up rather
        /// than how far the fixes wandered getting there. It used to borrow
        /// `shortestOnFootInsideARide`, which is a number of seconds, so the
        /// comparison was nonsense that happened to be in the right range.
        public var stationMove: Double = 200
        /// Hops in a chain before the chain may be judged as a whole.
        ///
        /// One silence is a lost signal. Three in a row, each ending
        /// several hundred metres further on, is a train stopping at
        /// stations.
        public var stopsInAChain: Int = 3
        /// Metres a chain of hops has to cover before its overall speed is
        /// worth reading.
        public var rideGoesAtLeast: Double = 1000
        /// Metres a second, averaged over a whole chain, that nobody keeps
        /// up on foot.
        ///
        /// Below the single-hop bar on purpose. Stations are often only
        /// three hundred metres apart and the gaps between fixes run to two
        /// minutes, so hop by hop a real ride can look like a brisk walk;
        /// over ten stops it cannot.
        public var chainPace: Double = 2.8
        /// How straight a chain has to be: the distance from one end of it
        /// to the other, against the distance covered getting there.
        ///
        /// A line bends, and some of them bend a great deal, so this is a
        /// low bar meant only to rule out going nowhere in particular. Half
        /// an hour of losing and finding the signal while moving about one
        /// neighbourhood comes out near zero; six stops up a line, however
        /// the line wanders, does not.
        public var straightEnough: Double = 0.5
        /// How much of a chain's time must have no fixes in it at all.
        ///
        /// This is what tells a train from a runner under trees. A train
        /// gives fixes at the stations and nowhere else; a runner loses the
        /// sky now and then and has it back the rest of the time.
        public var silentShare: Double = 0.6
        /// Metres a second, held for `sustainedFor`, that no human sustains.
        ///
        /// Below this, Core Motion is believed over speed, because a bus in
        /// traffic and a runner are the same speed. Above it there is
        /// nothing to weigh: the fastest mile ever run averages under seven
        /// metres a second, so an elevated train in plain sight of the sky
        /// is a ride whatever the phone calls it.
        public var impossiblePace: Double = 8
        /// How short a group of fixes against a ride has to be before it is
        /// asked to prove somebody walked.
        ///
        /// Seven minutes: long enough for a change of platform or a wait on
        /// one, short enough that a real walk out of a station is well past
        /// it and never questioned.
        public var spotPassedThrough: Double = 420
        /// What counts as a long silence on the far side of such a group.
        public var longSilence: Double = 600
        /// The shortest piece of a ride the pedometer may take back.
        public var stepsTakeBackAtLeast: Double = 10
        /// How far past its stated accuracy a fix is still allowed to be.
        ///
        /// `horizontalAccuracy` is a sixty-eight per cent radius, so about
        /// a third of fixes land outside it even when it is honest, and
        /// underground it is not honest: the phone has nothing but a
        /// station's worth of wifi to go on and reports confidently from a
        /// hundred metres out. Taking it at face value made a platform's
        /// scatter look like somebody walking.
        ///
        /// Widening it cannot bring back a real walk, because what keeps a
        /// walk is `progressShows` — its shape — and no allowance here
        /// changes that.
        public var accuracyIsOptimistic: Double = 1.6
        /// How straight a short group's fixes have to run before they are
        /// progress rather than scatter.
        ///
        /// This is the measure that works where the others do not. On a
        /// platform the phone reports from a hundred metres out and the
        /// fixes bounce around one point, so they cover a mile between them
        /// and end up where they started; walking a block from one platform
        /// to another, the same wobble runs along a line. Neither distance
        /// nor accuracy separates those, and the shape of them does.
        public var progressShows: Double = 0.5
        /// Standing in about the same place, allowing for accuracy on top.
        public var sameSpot: Double = 60
        /// How long a still spell against the start or end of a ride is
        /// taken to be the platform rather than the walk to the station.
        public var platformWait: Double = 600
        /// Metres a second of actual progress that still counts as standing.
        ///
        /// What separates waiting for a train from walking to the train is
        /// not how far the fixes are scattered — underground they scatter
        /// either way — but whether they get anywhere. Somebody walking to
        /// the station is making a steady metre and a bit a second; somebody
        /// standing on the platform is making none of it.
        public var stillPace: Double = 0.25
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
        /// The longest a fix may be missing from a stretch that is being
        /// read as continuous walking.
        ///
        /// This is what keeps a train out. Core Motion saying "unknown"
        /// over a walk and over a subway hop look alike in the labels; what
        /// does not look alike is the fixes. Walking, they arrive the whole
        /// way. Underground they stop, and a silence of half a minute in
        /// the middle of what claims to be a minute's walking means the
        /// person was somewhere the sky is not.
        /// How much of a chain's time has to be hops that are possible on
        /// foot before an impossible one is treated as a bad fix.
        ///
        /// Half. Below that the walking is the exception rather than the
        /// rule, and a ride with one slow hop in it stays a ride.
        public var mostlyWalked: Double = 0.5

        public var fixesKeepComing: Double = 30
        /// How long a window progress is measured over.
        ///
        /// Long enough that a fix's own error is small beside the ground
        /// covered in it — half a minute of walking is forty metres and a
        /// fix is out by ten — and short enough that turning a corner
        /// costs only the corner.
        public var progressWindow: Double = 30
        /// The shortest stretch of unnamed walking worth keeping.
        ///
        /// Shorter than this and the stretch is a label changing its mind
        /// rather than a walk, and the folds either side of it already join
        /// the walking back together.
        public var unnamedWalkLasts: Double = 30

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
        /// Which rule decided this, in words.
        ///
        /// Carried so that the judging can be read back rather than
        /// guessed at. Fourteen rules run over a day in a fixed order,
        /// each able to overturn the last, and when the answer on the map
        /// is wrong the useful question is not what it decided but which
        /// rule decided it.
        public var because: String = ""
        public var seconds: Double { max(0, end - start) }

        public init(travel: Travel, start: Double, end: Double,
                    because: String = "") {
            self.travel = travel
            self.start = start
            self.end = end
            self.because = because
        }

        /// Equality is the verdict and the times. The wording is an
        /// explanation of a decision, not part of it, and two stretches
        /// that say the same thing about the same minutes are the same
        /// however they came to it.
        public static func == (one: Stretch, other: Stretch) -> Bool {
            one.travel == other.travel && one.start == other.start
                && one.end == other.end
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
            ordered.append(Stretch(travel: travel(of: spell.kind), start: spell.start,
                                   end: end,
                                   because: "Core Motion said \(spell.kind)"))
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
        stretches = foldPausesIntoWalks(stretches, samples: samples, steps: steps)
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
            result[index].because = "a stop short enough to be traffic, inside a ride"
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
    ///
    /// Folding on the shape of the day alone was too generous. Walking,
    /// twenty minutes of something unnamed, walking again is a crossing
    /// only if nobody went anywhere in the middle; otherwise it is a bus
    /// ride between two walks, or a lift, and calling it part of the walk
    /// draws a line down whatever route it took. So the fixes have to agree
    /// that the stop was a stop: the one before it, the ones inside it and
    /// the one after it all in about the same place, with each fix's own
    /// claimed accuracy allowed on top, because standing in a shop doorway
    /// is reported from a hundred metres away and still means standing.
    private func foldPausesIntoWalks(_ stretches: [Stretch],
                                     samples: [LocationSample],
                                     steps: [Steps] = []) -> [Stretch] {
        var result = stretches
        for index in 1..<max(1, result.count - 1) where index + 1 < result.count {
            guard result[index].travel == .unclear,
                  result[index].seconds <= configuration.pauseInAWalk,
                  result[index - 1].travel == .onFoot,
                  result[index + 1].travel == .onFoot else { continue }
            // Either nobody moved — a crossing, a shop window — or they
            // moved on their feet the whole way. Both are the walk.
            guard stayedPut(result[index], samples: samples)
                    || keptWalking(result[index], samples: samples, steps: steps)
            else { continue }
            result[index].travel = .onFoot
            result[index].because = stayedPut(result[index], samples: samples)
                ? "a pause in a walk, and the fixes say nobody moved"
                : "Core Motion would not name it, but the fixes kept coming "
                    + "at a walking pace"
        }
        return result
    }

    /// Whether a stretch Core Motion declined to name was somebody walking
    /// straight through it.
    ///
    /// Requiring a stop to have been a stop was right for the thing it was
    /// written for — a bus between two walks must not become part of the
    /// walk — and wrong for how often Core Motion simply does not know. It
    /// reports "unknown" for minutes at a time, and it is slow to leave
    /// "stationary" after somebody sets off: the label lags the legs. Both
    /// land in the middle of a walk with walking on either side, both used
    /// to fail `stayedPut` precisely because the person was walking, and
    /// what was taken off the map was the walking itself.
    ///
    /// So the fixes are asked instead of the label, and they answer three
    /// questions a vehicle cannot. Did they keep arriving — a train has no
    /// sky and a car on a motorway has no stops. Did the ground go by at a
    /// pace somebody walks, measured both overall and as a line rather than
    /// a scatter. And where the pedometer counted anything at all, does it
    /// agree — a passenger takes no steps, and that is the one piece of
    /// evidence a bus in slow traffic cannot imitate.
    private func keptWalking(_ stretch: Stretch, samples: [LocationSample],
                             steps: [Steps]) -> Bool {
        guard stretch.seconds >= configuration.unnamedWalkLasts else { return false }
        let inside = samples
            .filter { $0.timestamp >= stretch.start && $0.timestamp <= stretch.end
                      && $0.horizontalAccuracy >= 0 }
            .sorted { $0.timestamp < $1.timestamp }
        guard let first = inside.first, let last = inside.last, inside.count >= 3
        else { return false }

        // Fixes the whole way, and the whole of the stretch covered by
        // them. A walk with a hole in it is not this case: it is a gap, and
        // what happened in it is for the gap evidence to say.
        guard first.timestamp - stretch.start <= configuration.fixesKeepComing,
              stretch.end - last.timestamp <= configuration.fixesKeepComing
        else { return false }
        for (a, b) in zip(inside, inside.dropFirst())
        where b.timestamp - a.timestamp > configuration.fixesKeepComing {
            return false
        }

        // Where the pedometer has anything to say, it settles it. Silence
        // from it is not evidence either way: a phone in a bag on a bus
        // counts nothing and so does a phone on a table.
        let counted = steps.filter { $0.start < stretch.end && $0.end > stretch.start }
        if !counted.isEmpty {
            let taken = counted.reduce(0) { $0 + $1.steps }
            let over = counted.reduce(0.0) {
                $0 + max(0, min($1.end, stretch.end) - max($1.start, stretch.start))
            }
            if over > 0 {
                let cadence = Double(taken) / over
                guard cadence >= configuration.walkingCadence else { return false }
            }
        }

        // At a pace somebody walks, and having got somewhere further off
        // than the fixes' own error. Neither is measured the obvious way.
        //
        // Not the distance between one fix and the next added up: at a fix
        // every few seconds, each one a few metres out, the jitter is
        // larger than the step, and a walk measured that way comes out at
        // four metres a second. Not the straight line from the first fix to
        // the last either, because a walk round a block ends where it
        // began — which is why requiring straightness, which is the right
        // test for a platform, threw away three minutes of real walking
        // here. What is left is progress over windows long enough for the
        // jitter to cancel and short enough for a corner not to.
        let extent = inside.map { Geo.distance(first.coordinate, $0.coordinate) }.max() ?? 0
        let doubt = (max(0, first.horizontalAccuracy) + max(0, last.horizontalAccuracy))
            * configuration.accuracyIsOptimistic
        guard extent >= configuration.shortWalkGoesAtLeast, extent > doubt else {
            return false
        }
        return configuration.walkingPace.contains(progress(along: inside))
    }

    /// Ground covered per second, measured over windows rather than fix by
    /// fix, so the error in each fix cancels instead of accumulating.
    private func progress(along inside: [LocationSample]) -> Double {
        guard let first = inside.first, let last = inside.last else { return 0 }
        let seconds = max(1, last.timestamp - first.timestamp)
        // Never fewer than three windows. A window longer than the stretch
        // it is measuring turns this back into the straight line from the
        // first fix to the last — and a vehicle that goes round a block and
        // comes back then reads as having gone nowhere, which is how a bus
        // at five metres a second passed as somebody walking.
        let window = max(1, min(configuration.progressWindow, seconds / 3))
        var covered = 0.0
        var anchor = first
        for sample in inside.dropFirst() {
            guard sample.timestamp - anchor.timestamp >= window else { continue }
            covered += Geo.distance(anchor.coordinate, sample.coordinate)
            anchor = sample
        }
        covered += Geo.distance(anchor.coordinate, last.coordinate)
        return covered / seconds
    }

    /// Whether the fixes around a stop say nobody moved.
    ///
    /// With no fixes anywhere near it there is nothing to go on, and the
    /// shape of the day is all the evidence there is — which is where this
    /// started, and is still the right answer for a walk recorded before
    /// any of this was kept.
    private func stayedPut(_ stretch: Stretch, samples: [LocationSample]) -> Bool {
        let usable = samples.filter { $0.horizontalAccuracy >= 0 }
        let before = usable.last { $0.timestamp <= stretch.start }
        let after = usable.first { $0.timestamp >= stretch.end }
        let inside = usable.filter { $0.timestamp > stretch.start && $0.timestamp < stretch.end }
        let around = ([before] + inside.map { Optional($0) } + [after]).compactMap { $0 }
        guard let anchor = around.first, around.count > 1 else { return true }
        return around.allSatisfy { sameSpot($0, anchor) }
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
    public func readSustainedSpeed(_ samples: [LocationSample],
                                   over bar: Double? = nil) -> [Stretch] {
        guard samples.count > 1 else { return [] }
        let bar = bar ?? configuration.ridingSpeed
        var fast: [Stretch] = []
        var runStart: Double?
        var lastFast: Double?
        var previous: LocationSample?

        for sample in samples {
            let speed = speedAt(sample, after: previous)
            previous = sample
            if let speed, speed >= bar {
                if runStart == nil { runStart = sample.timestamp }
                lastFast = sample.timestamp
            } else if let began = runStart, let until = lastFast {
                // Ends at the last fix that was actually fast, not at the
                // first one that was not. Those are the same instant while
                // the fixes keep coming, and nothing alike when they stop:
                // a short drive followed by a silence and then a walk used
                // to come out as one ride lasting the whole silence, and it
                // took the walk at the far end of it with it.
                if until - began >= configuration.sustainedFor {
                    fast.append(Stretch(travel: .riding, start: began, end: until,
                                        because: "held above "
                                            + "\(Int(bar)) m/s for long enough"))
                }
                runStart = nil
                lastFast = nil
            }
        }
        if let began = runStart, let until = lastFast,
           until - began >= configuration.sustainedFor {
            fast.append(Stretch(travel: .riding, start: began, end: until,
                                because: "held above \(Int(bar)) m/s for long enough"))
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
    public func readImpossibleJumps(_ samples: [LocationSample],
                                    steps: [Steps] = []) -> [Stretch] {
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

        // Every silence, with where it started and where it ended up.
        var hops: [Hop] = []
        for (index, pair) in zip(groups, groups.dropFirst()).enumerated() {
            guard let from = pair.0.last, let to = pair.1.first else { continue }
            let seconds = to.timestamp - from.timestamp
            guard seconds > 0 else { continue }
            let metres = Geo.distance(from.coordinate, to.coordinate)
            // A move has to be bigger than the error it could be made of.
            let doubt = (from.horizontalAccuracy + to.horizontalAccuracy) * 2
            let real = metres > doubt
            hops.append(Hop(
                before: index, from: from, to: to, metres: metres, seconds: seconds,
                // Conclusive on its own: far enough, fast enough, and not
                // made of doubt. Nobody walks eight hundred metres in a
                // minute, and that is a distance and a time rather than an
                // opinion about what somebody was doing.
                conclusive: real
                    && metres >= configuration.jumpAtLeast
                    && metres / seconds > configuration.ridingSpeed,
                real: real))
        }
        guard !hops.isEmpty else { return [] }

        // Chain the hops that are linked by a station: fixes that came back
        // briefly, in about one place, before going quiet again. Short and
        // slow hops are chained along with the rest, because a ride is not
        // broken up by two stations happening to be close together.
        var chains: [[Hop]] = []
        for hop in hops {
            if let last = chains.last?.last, linked(last, hop, in: groups) {
                chains[chains.count - 1].append(hop)
            } else {
                chains.append([hop])
            }
        }

        var rides: [Stretch] = []
        for chain in chains {
            guard let head = chain.first, let tail = chain.last else { continue }
            switch rode(chain, steps: steps) {
            case .no:
                continue
            case .onlyTheWildOnes:
                // A walk with a bad fix in it. The fix itself is still a
                // move nobody made, so the moment it sits in comes out;
                // the walk either side of it stays a walk.
                for hop in chain where hop.conclusive {
                    rides.append(Stretch(travel: .riding, start: hop.from.timestamp,
                                         end: hop.to.timestamp,
                                         because: "one move nobody could have made on "
                                            + "foot, in a stretch that is otherwise "
                                            + "walking: a bad fix"))
                }
                continue
            case .yes:
                break
            }
            var ride = Stretch(travel: .riding, start: head.from.timestamp,
                               end: tail.to.timestamp,
                               because: chain.count == 1
                                ? "the fixes stopped and picked up again somewhere "
                                    + "nobody could have walked to in the time"
                                : "\(chain.count) silences in a row, covering ground "
                                    + "at a pace nobody holds on foot")
            // The platform belongs to the ride. On an elevated line the
            // fixes keep coming while somebody stands waiting, and left out
            // of the ride that wait is a walk that went nowhere, drawn as a
            // circle of street by every station. Only the still part is
            // taken, so the walk to the station is left alone.
            ride.start = stoodStill(before: head.from, in: groups[head.before],
                                    steps: steps)
            if tail.before + 1 < groups.count {
                ride.end = stoodStill(after: tail.to, in: groups[tail.before + 1],
                                      steps: steps)
            }
            rides.append(ride)
        }
        return rides
    }

    /// One silence: where the fixes stopped, and where they picked up.
    private struct Hop {
        /// Index of the group of fixes this silence follows.
        var before: Int
        var from: LocationSample
        var to: LocationSample
        var metres: Double
        var seconds: Double
        var conclusive: Bool
        var real: Bool
    }

    /// Whether the fixes between two silences look like a station.
    private func linked(_ first: Hop, _ second: Hop, in groups: [[LocationSample]]) -> Bool {
        let between = second.from.timestamp - first.to.timestamp
        guard between >= 0, between <= configuration.stationStop else { return false }
        let group = groups.indices.contains(second.before) ? groups[second.before] : []
        guard let arrived = group.first, let left = group.last else { return true }
        // How far they ended up from where they appeared, not how far the
        // fixes wandered getting there. Underground the fixes wander a long
        // way without anybody moving — a hundred metres each way, every
        // fifteen seconds — so adding up the steps between them says more
        // about the ceiling than about the person. Changing platforms ends
        // a hundred metres from where it started; walking out of the
        // station and down the road does not.
        return Geo.distance(arrived.coordinate, left.coordinate)
            <= configuration.stationMove
    }

    /// What a chain of silences was.
    private enum Rode {
        /// Not a ride. Every hop in it is left alone.
        case no
        /// A ride, from the start of the first hop to the end of the last.
        case yes
        /// A walk with one or more impossible moves in it. The impossible
        /// moves come out — nobody made them — and the rest stays walking.
        case onlyTheWildOnes
    }

    /// Whether a chain of silences was a ride.
    ///
    /// A chain is judged as a whole. A real ride between close stations
    /// gives hops of a few hundred metres with a minute or two of nothing
    /// between them, and no one of those is evidence; a dozen of them in a
    /// row, covering a mile at a pace nobody holds on foot, with the great
    /// majority of the time showing no fixes at all, is not something
    /// walking explains.
    ///
    /// A hop nobody could have walked used to carry the whole chain on its
    /// own, and that is what erased a real walk. An old walk recorded in
    /// pieces — a minute of fixes, then several minutes of nothing, for
    /// half an hour — is a chain of hops by this reading, because each
    /// piece is short enough to look like a station platform. Let the app
    /// surface once in the middle of it and be handed a cell tower a mile
    /// away, and that single fix is a mile in forty seconds: conclusive,
    /// and in the old rule enough to call the entire half hour a train.
    ///
    /// So a conclusive hop now proves itself and nothing more. If the hops
    /// around it carry most of the time and all of them go at a walking
    /// pace, the walk is the explanation and the wild hop is a bad fix.
    private func rode(_ chain: [Hop], steps: [Steps]) -> Rode {
        guard let head = chain.first, let tail = chain.last else { return .no }
        guard chain.contains(where: { $0.real }) else { return .no }
        let seconds = tail.to.timestamp - head.from.timestamp
        guard seconds > 0 else { return .no }
        let wild = chain.contains { $0.conclusive }
        let metres = chain.reduce(0.0) { $0 + $1.metres }

        // The pedometer settles it where it can, and it settles it first:
        // a passenger takes no steps. Asked only at the end, as it was, it
        // never got a say about the cases a single hop had already
        // decided — which were the ones that needed it.
        let counted = steps.filter { $0.start < tail.to.timestamp && $0.end > head.from.timestamp }
        if !counted.isEmpty {
            let taken = counted.reduce(0) { $0 + $1.steps }
            let over = counted.reduce(0.0) {
                $0 + max(0, min($1.end, tail.to.timestamp) - max($1.start, head.from.timestamp))
            }
            if over > 0, Double(taken) / over >= configuration.walkingCadence {
                return wild ? .onlyTheWildOnes : .no
            }
        }

        // The hops that are not impossible on their own. If they cover most
        // of the time and every one of them goes no faster than somebody
        // walks, then what happened over this stretch was walking, and a
        // single impossible move in the middle of it is a bad fix rather
        // than a train.
        if wild {
            let steady = chain.filter { !$0.conclusive }
            let held = steady.reduce(0.0) { $0 + $1.seconds }
            let allOnFoot = steady.allSatisfy {
                $0.metres / $0.seconds <= configuration.walkingPace.upperBound
            }
            if !steady.isEmpty, allOnFoot, held / seconds >= configuration.mostlyWalked {
                return .onlyTheWildOnes
            }
            return .yes
        }

        guard chain.count >= configuration.stopsInAChain else { return .no }
        guard metres >= configuration.rideGoesAtLeast else { return .no }
        guard metres / seconds > configuration.chainPace else { return .no }

        // Going somewhere, rather than going round.
        let across = Geo.distance(head.from.coordinate, tail.to.coordinate)
        guard across / metres >= configuration.straightEnough else { return .no }

        // Mostly silence, or it is somebody out in the open losing the
        // signal now and then rather than somebody underground.
        let quiet = chain.reduce(0.0) { $0 + $1.seconds }
        guard quiet / seconds >= configuration.silentShare else { return .no }
        return .yes
    }

    /// Where a still spell against the end of a group of fixes began.
    ///
    /// Walks backwards from the last fix for as long as the fixes stay in
    /// about the same place, so that a wait on the platform joins the ride
    /// while the walk to the station does not.
    private func stoodStill(before last: LocationSample, in group: [LocationSample],
                            steps: [Steps]) -> Double {
        var at = last.timestamp
        var travelled = 0.0
        var previous = last
        for sample in group.reversed() {
            travelled += Geo.distance(previous.coordinate, sample.coordinate)
            previous = sample
            let span = last.timestamp - sample.timestamp
            guard span <= configuration.platformWait else { break }
            // Too short to tell standing from a slow step; the trim either
            // side of a ride covers that much on its own.
            guard span >= configuration.quietFor else { continue }
            guard !walked(from: sample.timestamp, to: last.timestamp, steps: steps),
                  stillOver(span, moved: Geo.distance(sample.coordinate, last.coordinate),
                            doubt: max(0, last.horizontalAccuracy)
                                + max(0, sample.horizontalAccuracy),
                            travelled: travelled)
            else { break }
            at = sample.timestamp
        }
        return at
    }

    /// Where a still spell against the start of a group of fixes ended.
    private func stoodStill(after first: LocationSample, in group: [LocationSample],
                            steps: [Steps]) -> Double {
        var at = first.timestamp
        var travelled = 0.0
        var previous = first
        for sample in group {
            travelled += Geo.distance(previous.coordinate, sample.coordinate)
            previous = sample
            let span = sample.timestamp - first.timestamp
            guard span <= configuration.platformWait else { break }
            guard span >= configuration.quietFor else { continue }
            guard !walked(from: first.timestamp, to: sample.timestamp, steps: steps),
                  stillOver(span, moved: Geo.distance(sample.coordinate, first.coordinate),
                            doubt: max(0, first.horizontalAccuracy)
                                + max(0, sample.horizontalAccuracy),
                            travelled: travelled)
            else { break }
            at = sample.timestamp
        }
        return at
    }

    /// Whether the pedometer and the fixes together account for a span as
    /// walking, with nothing left to doubt about it.
    private func vouched(_ from: Double, _ to: Double,
                         samples: [LocationSample], steps: [Steps]) -> Bool {
        walked(from: from, to: to, steps: steps)
            && wentSomewhere(from: from, to: to, samples: samples)
    }

    /// The parts of a ride somebody walked, given back to them.
    ///
    /// A ride is laid down over whole chains of hops, and that is right:
    /// changing trains does not end a journey, and a chain broken at every
    /// transfer left stations lit all down the line. But the ground between
    /// two platforms is ground somebody covered on their feet, and the
    /// decision on it is plain — a transfer stays on the map, however
    /// short, as long as they actually walked it.
    ///
    /// So the pedometer is allowed to take back what it saw. It is the only
    /// witness that can: underground the fixes are a cloud in roughly one
    /// place either way, and the difference between crossing a platform and
    /// standing on one is a hundred and fifty steps. The fixes still have to
    /// agree that the cloud moved, and at a pace somebody walks, so that a
    /// train counting its own vibration as footsteps cannot carve up the
    /// ride it is in the middle of.
    private func giveBackWhatTheStepsShow(_ stretches: [Stretch],
                                          samples: [LocationSample],
                                          steps: [Steps]) -> [Stretch] {
        guard !steps.isEmpty else { return stretches }
        let windows = steps.sorted { $0.start < $1.start }
        var result: [Stretch] = []
        for stretch in stretches {
            guard stretch.travel == .riding else {
                result.append(stretch)
                continue
            }
            var at = stretch.start
            for window in windows
            where window.start < stretch.end && window.end > stretch.start {
                let from = max(window.start, at)
                let to = min(window.end, stretch.end)
                guard to - from >= configuration.stepsTakeBackAtLeast else { continue }
                let over = window.end - window.start
                guard over > 0,
                      Double(window.steps) / over >= configuration.walkingCadence
                else { continue }
                guard wentSomewhere(from: from, to: to, samples: samples) else { continue }
                if from > at {
                    result.append(Stretch(travel: .riding, start: at, end: from,
                                          because: stretch.because))
                }
                result.append(Stretch(travel: .onFoot, start: from, end: to,
                                      because: "the pedometer counted steps at a "
                                        + "walking cadence inside a ride"))
                at = to
            }
            if at < stretch.end {
                result.append(Stretch(travel: .riding, start: at, end: stretch.end,
                                      because: stretch.because))
            }
        }
        return result
    }

    /// Whether the fixes over a span moved, at a pace somebody walks.
    private func wentSomewhere(from: Double, to: Double,
                               samples: [LocationSample]) -> Bool {
        let inside = samples.filter { $0.timestamp >= from && $0.timestamp <= to }
        guard let a = inside.first, let b = inside.last, inside.count >= 2 else { return false }
        let seconds = max(1, b.timestamp - a.timestamp)
        let net = Geo.distance(a.coordinate, b.coordinate)
        return configuration.walkingPace.contains(net / seconds)
    }

    /// Whether the pedometer says somebody was walking over a span.
    ///
    /// The plainest evidence there is, and the thing that keeps a transfer
    /// on the map: changing platforms takes a hundred and fifty steps and
    /// waiting on one takes none. Without it the fixes alone cannot tell
    /// the two apart — underground both are a cloud of bad positions in
    /// roughly one place, and the walking one is only a hundred metres
    /// wide.
    ///
    /// Silence from the pedometer is not evidence of standing still: it
    /// answers false, and the fixes decide.
    private func walked(from: Double, to: Double, steps: [Steps]) -> Bool {
        let counted = steps.filter { $0.start < to && $0.end > from }
        guard !counted.isEmpty else { return false }
        let taken = counted.reduce(0) { $0 + $1.steps }
        let over = counted.reduce(0.0) {
            $0 + max(0, min($1.end, to) - max($1.start, from))
        }
        guard over > 0 else { return false }
        return Double(taken) / over >= configuration.walkingCadence
    }

    private func stillOver(_ span: Double, moved: Double, doubt: Double = 0,
                           travelled: Double = 0) -> Bool {
        guard span > 0 else { return false }
        if moved <= configuration.sameSpot, moved / span <= configuration.stillPace {
            return true
        }
        // Or further than that, but no further than the fixes' own error can
        // account for, and scattered about one point rather than running
        // along a line.
        //
        // This is the platform. Underground the phone reports from a
        // hundred metres out, so it shows a hundred metres of movement with
        // nobody taking a step, and a sixty-metre allowance is crossed by
        // the first fix. Those fixes bounce back and forth, covering a mile
        // between them and ending where they started. Walking away from the
        // station shows the same wobble, but in a line — so the shape of
        // them separates the two where neither distance nor accuracy can.
        guard moved <= doubt * configuration.accuracyIsOptimistic,
              travelled > 0 else { return false }
        return moved / travelled < configuration.progressShows
    }

    /// Two fixes in about the same place, allowing for what each of them
    /// claimed to be sure of.
    private func sameSpot(_ a: LocationSample, _ b: LocationSample) -> Bool {
        let allowed = configuration.sameSpot
            + max(0, a.horizontalAccuracy) + max(0, b.horizontalAccuracy)
        return Geo.distance(a.coordinate, b.coordinate) <= allowed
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
        // Except where the speed is past arguing with. An elevated train
        // runs in full sight of the sky, so the fixes never stop and there
        // is no silence to read; what there is instead is half an hour at
        // fifteen metres a second while the phone says walking. Core Motion
        // is believed up to the point where no person could be doing it.
        for fast in readSustainedSpeed(samples, over: configuration.impossiblePace) {
            rides.append(fast)
        }
        // A move nobody could have walked is not an opinion to be weighed
        // against Core Motion's, so this one is added whatever the phone
        // said. On the subway the phone says walking, or says nothing
        // confidently for half an hour, and either way the fixes show a
        // mile covered between one group and the next.
        rides.append(contentsOf: readImpossibleJumps(samples, steps: steps))
        rides.sort { $0.start < $1.start }

        var result: [Stretch] = []
        var at = first.timestamp
        let finish = last.timestamp
        for ride in rides where ride.end > at {
            let from = max(ride.start, at)
            if from > at {
                result.append(Stretch(travel: .unclear, start: at, end: from,
                                      because: "nothing claimed this time"))
            }
            result.append(Stretch(travel: .riding, start: from, end: min(ride.end, finish),
                                  because: ride.because))
            at = min(ride.end, finish)
        }
        if at < finish {
            result.append(Stretch(travel: .unclear, start: at, end: finish,
                                  because: "nothing claimed this time"))
        }

        // Before anything else is marked: the parts of a ride the pedometer
        // says were walked, handed back.
        result = giveBackWhatTheStepsShow(result, samples: samples, steps: steps)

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
        // A sliver of not-knowing against a ride belongs to the ride.
        //
        // Getting off a train leaves a few seconds that nothing accounts
        // for: the jump evidence ends at the first fix of the last station,
        // while whatever Core Motion was saying runs to the end of it. Left
        // as its own stretch, that sliver stands between the ride and the
        // walk — and then the walk no longer looks as though it begins at a
        // ride, so the seconds that are genuinely unknowable at that
        // boundary are not dropped, and the station is drawn as a short
        // length of street. It is at most `blurAtTheEdges` long, which is
        // precisely the ground already held to be unknowable there.
        result = result.indices.map { index in
            var stretch = result[index]
            guard stretch.travel == .unclear,
                  stretch.seconds <= configuration.blurAtTheEdges else { return stretch }
            let rideBefore = index > 0 && result[index - 1].travel == .riding
            let rideAfter = index + 1 < result.count && result[index + 1].travel == .riding
            guard rideBefore || rideAfter else { return stretch }
            stretch.travel = .riding
            stretch.because = "a few seconds of not knowing against a ride, "
                + "which belong to the ride"
            return stretch
        }

        let covered = told.map { ($0.start, $0.end) }
        result = result.map { stretch in
            guard stretch.travel == .unclear else { return stretch }
            let anyoneAsked = covered.contains { $0.0 < stretch.end && $0.1 > stretch.start }
            guard !anyoneAsked else { return stretch }
            var known = stretch
            known.travel = .onFoot
            known.because = "Core Motion was never asked about this time, and "
                + "speed ruled out a ride"
            return known
        }
        // And last: a short group of fixes against a ride, which only
        // counts as walking if it shows somebody actually walking.
        result = dropSpotsPassedThrough(result, samples: samples, steps: steps)
        return join(result.filter { $0.seconds > 0 })
    }

    /// A place somebody only passed through lights nothing.
    ///
    /// The last thing left on a real map after the subway was recognised:
    /// one small lit circle at a station the train merely stopped at. The
    /// ride either side of it was read correctly; what was left over was
    /// the minute or two of fixes from the platform itself, and those were
    /// treated as walking because nothing else had a claim on them.
    ///
    /// So a short group of fixes with a ride on one side, and a ride or a
    /// long silence on the other, has to show that somebody was on their
    /// feet. Not that they were somewhere — a platform is somewhere — but
    /// that they moved: steps at a walking cadence, or a line of fixes that
    /// goes from one place to another rather than scattering about one.
    ///
    /// Where it cannot tell, it keeps the walking. A transfer on foot is a
    /// real walk through a real place and belongs on the map; only staying
    /// put does not.
    private func dropSpotsPassedThrough(_ stretches: [Stretch],
                                        samples: [LocationSample],
                                        steps: [Steps]) -> [Stretch] {
        var result = stretches
        let usable = samples.filter { $0.horizontalAccuracy >= 0 }
        for index in result.indices where result[index].travel == .onFoot {
            guard result[index].seconds <= configuration.spotPassedThrough else { continue }
            let rideBefore = index > 0 && result[index - 1].travel == .riding
            let rideAfter = index + 1 < result.count && result[index + 1].travel == .riding
            guard rideBefore || rideAfter else { continue }
            // The far side has to be a ride as well, or a long silence, or
            // the end of what was recorded. A group with ordinary walking
            // running on from it is part of that walk and is left alone.
            if !(rideBefore && rideAfter) {
                let quiet = rideBefore
                    ? silenceAfter(result[index], in: usable)
                    : silenceBefore(result[index], in: usable)
                guard quiet >= configuration.longSilence else { continue }
            }
            guard !movedOnFoot(result[index], samples: usable, steps: steps) else { continue }
            result[index].travel = .unclear
            result[index].because = "a short group of fixes against a ride, with "
                + "no sign that anybody was on their feet"
        }
        return result
    }

    /// Whether a short group of fixes shows somebody on their feet.
    private func movedOnFoot(_ stretch: Stretch, samples: [LocationSample],
                             steps: [Steps]) -> Bool {
        let inside = samples.filter { $0.timestamp >= stretch.start && $0.timestamp <= stretch.end }
        // Nothing to read is not evidence of standing still.
        guard let first = inside.first, let last = inside.last, inside.count >= 3 else {
            return true
        }

        // The pedometer settles it where it can, and it is the plainest
        // evidence there is: somebody changing platforms takes steps and
        // somebody waiting on one does not.
        let counted = steps.filter { $0.start < stretch.end && $0.end > stretch.start }
        if !counted.isEmpty {
            let taken = counted.reduce(0) { $0 + $1.steps }
            let over = counted.reduce(0.0) {
                $0 + max(0, min($1.end, stretch.end) - max($1.start, stretch.start))
            }
            if over > 0, Double(taken) / over >= configuration.walkingCadence { return true }
        }

        let net = Geo.distance(first.coordinate, last.coordinate)
        // Clearly further than the error it could be made of: somewhere else.
        let doubt = max(0, first.horizontalAccuracy) + max(0, last.horizontalAccuracy)
        if net > doubt { return true }

        // Or a line rather than a scatter, at a pace somebody walks.
        var travelled = 0.0
        for (a, b) in zip(inside, inside.dropFirst()) {
            travelled += Geo.distance(a.coordinate, b.coordinate)
        }
        guard travelled > 0 else { return false }
        let seconds = max(1, last.timestamp - first.timestamp)
        let pace = net / seconds
        return net / travelled >= configuration.progressShows
            && net >= configuration.shortWalkGoesAtLeast
            && configuration.walkingPace.contains(pace)
    }

    /// How long the fixes stop for after a stretch. Infinite at the end of
    /// the record, because nothing came after it at all.
    private func silenceAfter(_ stretch: Stretch, in samples: [LocationSample]) -> Double {
        let inside = samples.last { $0.timestamp <= stretch.end }
        guard let inside, let next = samples.first(where: { $0.timestamp > stretch.end })
        else { return .infinity }
        return next.timestamp - inside.timestamp
    }

    private func silenceBefore(_ stretch: Stretch, in samples: [LocationSample]) -> Double {
        let inside = samples.first { $0.timestamp >= stretch.start }
        guard let inside, let previous = samples.last(where: { $0.timestamp < stretch.start })
        else { return .infinity }
        return inside.timestamp - previous.timestamp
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
                if from > at {
                    result.append(Stretch(travel: .unclear, start: at, end: from,
                                          because: stretch.because))
                }
                result.append(Stretch(travel: travel, start: from,
                                      end: min(piece.end, stretch.end),
                                      because: piece.because))
                at = min(piece.end, stretch.end)
            }
            if at < stretch.end {
                result.append(Stretch(travel: .unclear, start: at, end: stretch.end,
                                      because: stretch.because))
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
            // Unless the pedometer can vouch for those seconds. The blur is
            // there because getting out of a vehicle is not knowable from
            // fixes alone — but it is knowable from steps, and where they
            // are counted at a walking cadence over ground that moved at a
            // walking pace, there is nothing uncertain left to trim. On a
            // short walk between two rides the blur was taking a seventh of
            // it from each end.
            let blurIn = rideBefore && !vouched(stretch.start,
                                                stretch.start + configuration.blurAtTheEdges,
                                                samples: samples, steps: steps)
            let blurOut = rideAfter && !vouched(stretch.end - configuration.blurAtTheEdges,
                                                stretch.end,
                                                samples: samples, steps: steps)
            let from = stretch.start + (blurIn ? configuration.blurAtTheEdges : 0)
            let to = stretch.end - (blurOut ? configuration.blurAtTheEdges : 0)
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

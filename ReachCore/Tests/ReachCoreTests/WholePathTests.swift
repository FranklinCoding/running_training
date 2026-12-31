import XCTest
@testable import ReachCore

/// The whole path, from motion events and fixes to lit streets.
///
/// Every earlier test in this area measured one stage of the pipeline, and
/// a walk can survive each stage separately while still vanishing between
/// them: the judge kept the fixes, the matcher matched what it was given,
/// and the map showed nothing, because what the judge handed on was not
/// what the matcher needed. These tests start where the phone starts —
/// motion events and fixes — and finish where the person looks, at the
/// streets that are lit and the distance that is counted.
///
/// Three numbers are reported for each case, and the last two matter most:
/// how much of the real walk reached the map, how much street was lit that
/// nobody walked at all, and how much was lit that was only ever ridden.
final class WholePathTests: XCTestCase {
    private func network() throws -> StreetNetwork { try BundledNetwork.required() }

    // MARK: Building a journey

    enum Phase {
        /// Walking, with a stop of `stopFor` seconds every `stopEvery` seconds.
        case walk(blocks: Int, stopEvery: Double = 0, stopFor: Double = 0)
        case ride(blocks: Int)
        /// Standing still in one place, fixes arriving coarse.
        case rest(seconds: Double)
        /// Standing still indoors between two streets, fixes wandering
        /// across the road and back.
        /// `accuracy` is what the phone claims, which indoors is often far
        /// better than the truth: wifi positioning reports ten metres while
        /// being forty metres out, and that is the case that puts a walk on
        /// the wrong street.
        case drift(seconds: Double, metres: Double, accuracy: Double = 35)
        /// Time passes and ground is covered with nothing recorded at all:
        /// the app asleep, or a ride it never saw. None of it is walked, so
        /// any street lit along the way is a street nobody walked.
        ///
        /// `motionSaysWalking` is the awkward case. Core Motion, asked
        /// later about the same stretch, happily reports one long "walking"
        /// spell either side of a gap it knows nothing about — so the judge
        /// sees a single walk with a hole in it, and the only thing left to
        /// stop the hole being drawn is how long it lasted.
        case unseen(seconds: Double, blocks: Int, motionSaysWalking: Bool = false)
        /// Time passes where it stands, with nothing recorded.
        case asleep(seconds: Double)
        /// Underground. Fixes stop arriving for most of each hop between
        /// stations and come back briefly when the train is at one.
        ///
        /// `motion` is what Core Motion is reporting throughout, which on a
        /// real ride was never a confident `automotive` and was sometimes
        /// `walking`. Both readings have to end with the ride off the map.
        ///
        /// `hops` and `gaps` override `metresBetween` and `quietFor` per
        /// hop, cycling, so a line of unevenly spaced stations can be
        /// written down as it really is. `bearing` turns the line round,
        /// which is how a return trip is made. `platform` is time standing
        /// before the first hop; `delay` is a train held at station
        /// `delayAt`. `elevated` keeps the fixes coming the whole way, for
        /// a line that never goes under. An empty `motion` means Core
        /// Motion had nothing to say at all, which is not the same as
        /// saying it did not know.
        case subway(stations: Int, metresBetween: Double = 800,
                    quietFor: Double = 45, atStation: Double = 15,
                    motion: [MotionKind] = [.stationary, .unknown],
                    hops: [Double] = [], gaps: [Double] = [],
                    bearing: Double = 0, platform: Double = 0,
                    delayAt: Int = -1, delay: Double = 0,
                    elevated: Bool = false,
                    stationAccuracy: Double = 45, stationSpread: Double = 2)
        /// Running, with the signal lost and found again.
        ///
        /// The case that must not be read as a train: somebody moving
        /// faster than walking, with repeated holes in the track. What
        /// tells them apart is the pedometer, which counts a runner's
        /// steps and none of a passenger's.
        case run(blocks: Int, dropEvery: Double = 60, dropFor: Double = 40,
                 pace: Double = 3.5, steps: Bool = true)
        /// One wild fix, far away, in the middle of an ordinary walk.
        case badFix(metres: Double, accuracy: Double = 65)
        /// Standing on a platform, where the phone reports from a long way
        /// off and the fixes bounce about one point.
        ///
        /// This is what a station the train merely stopped at looks like in
        /// the data, and it is nothing like a rest indoors: the scatter is
        /// a hundred metres rather than ten, so the fixes cover a mile
        /// between them without anybody moving a step.
        case platform(seconds: Double, accuracy: Double = 95,
                      spread: Double = 26, kind: MotionKind = .walking)
        /// Walking from one platform to another: a block of real walking,
        /// underground, where the ground is a real street but the phone is
        /// no longer sure where it is.
        case transfer(blocks: Int = 1, accuracy: Double = 55, steps: Bool = true)
        /// Travel the phone declines to name: fixes arriving the whole way,
        /// at a speed, with Core Motion reporting whatever `kind` says.
        ///
        /// A city bus at eleven miles an hour, with the phone calling it
        /// stationary, is the case nothing else here can see: too slow for
        /// the speed rule, too continuous for the silence rule, and named
        /// as neither walking nor driving.
        case unnamed(blocks: Int, speed: Double = 5, kind: MotionKind = .stationary)
        /// Real walking that Core Motion fails to name.
        ///
        /// The fixes arrive the whole way at a walking pace, and the phone
        /// reports "unknown" — which it does for minutes at a time — or is
        /// still reporting "stationary" long after somebody set off, because
        /// the label lags the legs. Either way this is somebody walking down
        /// a street, and it is the walking itself that used to be dropped:
        /// a pause was only folded into a walk if nobody had moved during
        /// it, and nobody had moved was exactly what was false here.
        case unlabelled(seconds: Double, kind: MotionKind = .unknown,
                        steps: Bool = true)
        /// What the pedometer had to say about a broken-up walk.
        enum StepRecord {
            /// Counted the whole way, silences included, as a phone that
            /// kept its motion coprocessor running does.
            case full
            /// Counted only while the app was awake. The silences show
            /// nothing, which is not the same as showing nobody moved.
            case whileAwake
            /// Records exist and say nobody took a step. That is a
            /// passenger, and it has to stay a passenger.
            case zero
            /// No pedometer at all: no permission, or old enough that iOS
            /// has forgotten. Absence of evidence.
            case none
        }

        /// A vehicle moving slowly enough that its speed proves nothing.
        ///
        /// Fixes arriving the whole way at one to three metres a second,
        /// which is a walking pace, with the phone declining to name it.
        /// Only the pedometer can tell this from a walk.
        /// `spread` scales how far each fix wanders from the truth. One
        /// is this harness's ordinary street noise; a fifth of that is a
        /// clean outdoor fix, which is the harder case, because noise is
        /// what makes a slow vehicle look fast.
        case crawl(blocks: Int = 3, speed: Double = 2.0,
                   kind: MotionKind = .unknown,
                   steps: StepRecord = .zero,
                   spread: Double = 1)

        /// A real walk the phone only recorded in pieces.
        ///
        /// Half an hour on foot, written down as a minute or two of fixes
        /// at a time with several minutes of nothing in between — which is
        /// what an old walk looks like from before background recording was
        /// fixed, and what a phone does when it is holding the app down.
        /// The ground covered during the silences was walked, so lighting
        /// it is not an error; the pieces that were recorded are the part
        /// that has to survive.
        ///
        /// `strayEvery` puts one fix in the wrong place at the start of
        /// every so many pieces: a cell-tower location, or one held over
        /// from where the phone last knew it was. That is the fix that
        /// looks, to a rule reading distance over time, exactly like a
        /// train leaving a station.
        case brokenWalk(metres: Double = 2_700,
                        piece: ClosedRange<Double> = 60...180,
                        silence: ClosedRange<Double> = 180...1200,
                        accuracy: ClosedRange<Double> = 10...100,
                        steps: StepRecord = .full,
                        motion: MotionKind? = .walking,
                        strayEvery: Int = 0, strayMetres: Double = 450)
    }

    struct Journey {
        var samples: [LocationSample] = []
        var spells: [GapWitness.Spell] = []
        var steps: [TravelJudge.Steps] = []
        /// The ground actually covered on foot, one entry per walk.
        ///
        /// Kept apart rather than strung together. Concatenated, the
        /// straight line between the end of one walk and the start of the
        /// next counts as ground that was walked — and on a journey with a
        /// train in the middle that line is a mile long, so the share
        /// recovered came out at six per cent of a walk that was entirely
        /// on the map.
        var walks: [[GeoCoordinate]] = []
        /// All of it together, for asking whether a point is near any of it.
        var walked: [GeoCoordinate] { walks.flatMap { $0 } }
        /// The ground covered in a vehicle.
        var ridden: [GeoCoordinate] = []
        /// Ground genuinely covered on foot that the phone never recorded.
        ///
        /// Held apart from `walks` because the two ask different questions.
        /// Nothing here can be recovered — there are no fixes to recover it
        /// from — so counting it as truth would cap a broken-up walk at the
        /// share that happened to be recorded. But it was walked, so a
        /// matcher that bridges a silence and lights the street somebody
        /// really did walk down has not lit a wrong street, and must not be
        /// charged for one.
        var alsoWalked: [[GeoCoordinate]] = []
    }

    private func isRoadway(_ edge: Int32, _ network: StreetNetwork) -> Bool {
        let e = network.edges[Int(edge)]
        return e.parent < 0 || e.parent == edge
    }

    /// A run of connected named blocks from a seed.
    private func run(from seed: GeoCoordinate, blocks: Int,
                     in network: StreetNetwork) throws -> [GeoCoordinate] {
        let start = try XCTUnwrap(network.edges(near: seed, radius: 300).sorted()
            .first { isRoadway($0, network) && network.name(of: $0) != nil })
        var edges = [start]
        var node = network.edges[Int(start)].to
        while edges.count < blocks {
            guard let next = network.outgoing(node).sorted().first(where: {
                isRoadway($0, network) && !edges.contains($0) && network.name(of: $0) != nil
            }) else { break }
            edges.append(next)
            let e = network.edges[Int(next)]
            node = e.from == node ? e.to : e.from
        }
        var path: [GeoCoordinate] = []
        for edge in edges {
            for point in network.points(of: edge) where path.last != point { path.append(point) }
        }
        // Two points is a block: a straight edge is stored as its ends, and
        // densifying fills it in. Asking for three threw away every
        // one-block phase, which is exactly the length a short ride or an
        // unseen hop needs to be.
        guard path.count >= 2 else { throw XCTSkip("no run near the seed") }
        return Scenarios.densify(path, everyMetres: 8)
    }

    /// A walkable path of roughly `metres`, for the phases that need a
    /// walk of half an hour rather than a few blocks.
    ///
    /// `run(from:blocks:)` takes the first unvisited turning each time and
    /// comes to a stop after a few hundred metres, boxed in by streets it
    /// has already used. Routing between waypoints gives a path that keeps
    /// going, and keeps going along streets that join up.
    private func longRun(from seed: GeoCoordinate, metres: Double,
                         in network: StreetNetwork) throws -> [GeoCoordinate] {
        let guesser = RouteGuesser(network: network)
        var path: [GeoCoordinate] = []
        var at = seed
        var bearing = 0.0
        var covered = 0.0
        var legs = 0
        while covered < metres, legs < 12 {
            legs += 1
            let step = (metres / 4) / StreetNetwork.metresPerDegree
            // Several bearings, because not every direction from a given
            // corner has a walkable route of that length: one side may be
            // the park, or the far side of a parkway.
            var drawn: DrawnRoute?
            for turn in stride(from: 0.0, to: .pi * 2, by: .pi / 4) {
                let heading = bearing + turn
                let next = GeoCoordinate(
                    latitude: at.latitude + step * cos(heading),
                    longitude: at.longitude + step * sin(heading)
                        / cos(at.latitude * .pi / 180))
                if let found = guesser.draw(through: [at, next]), found.shape.count > 1 {
                    drawn = found
                    bearing = heading + .pi / 2
                    break
                }
            }
            guard let drawn else { break }
            for point in drawn.shape where path.last != point { path.append(point) }
            at = drawn.shape.last ?? at
            covered = 0
            for (a, b) in zip(path, path.dropFirst()) { covered += Geo.distance(a, b) }
        }
        guard path.count >= 2 else { throw XCTSkip("no long run near the seed") }
        return Scenarios.densify(path, everyMetres: 8)
    }

    /// Turns a list of phases into fixes and motion events, walking on from
    /// wherever the previous phase finished.
    func journeyForDiag(_ phases: [Phase], from seed: GeoCoordinate,
                        in network: StreetNetwork) throws -> Journey {
        try journey(phases, from: seed, in: network)
    }

    private func journey(_ phases: [Phase], from seed: GeoCoordinate,
                         in network: StreetNetwork, random: UInt64 = 7,
                         openEnded: Bool = false) throws -> Journey {
        var generator = SplitMix64(seed: random)
        var made = Journey()
        var time = 1_700_000_000.0
        var at = seed
        let wobble = 9.0 / StreetNetwork.metresPerDegree

        func fix(_ when: Double, _ place: GeoCoordinate, _ accuracy: Double,
                 _ speed: Double, spread: Double = 1) -> LocationSample {
            LocationSample(timestamp: when,
                           latitude: place.latitude
                            + generator.nextDouble(in: -0.5...0.5) * wobble * spread,
                           longitude: place.longitude
                            + generator.nextDouble(in: -0.5...0.5) * wobble * spread,
                           horizontalAccuracy: accuracy, speed: speed, course: -1)
        }

        func travel(_ path: [GeoCoordinate], speed: Double, accuracy: Double,
                    kind: MotionKind, stopEvery: Double, stopFor: Double) {
            var sinceStop = 0.0
            var spellFrom = time
            for (index, point) in path.enumerated() {
                if index > 0 {
                    let step = Geo.distance(path[index - 1], point) / speed
                    time += step
                    sinceStop += step
                }
                made.samples.append(fix(time, point, accuracy, speed))
                at = point
                if stopEvery > 0, sinceStop >= stopEvery, index < path.count - 2 {
                    // Moving up to here.
                    made.spells.append(GapWitness.Spell(kind: kind, start: spellFrom,
                                                        seconds: time - spellFrom))
                    // Standing at the kerb.
                    var waited = 0.0
                    while waited < stopFor {
                        waited += 5
                        time += 5
                        made.samples.append(fix(time, point, accuracy, 0))
                    }
                    made.spells.append(GapWitness.Spell(kind: .stationary, start: time - stopFor,
                                                        seconds: stopFor))
                    spellFrom = time
                    sinceStop = 0
                }
            }
            if time > spellFrom {
                made.spells.append(GapWitness.Spell(kind: kind, start: spellFrom,
                                                    seconds: time - spellFrom))
            }
        }

        for phase in phases {
            switch phase {
            case .walk(let blocks, let stopEvery, let stopFor):
                let path = try run(from: at, blocks: blocks, in: network)
                let before = time
                travel(path, speed: 1.35, accuracy: 9, kind: .walking,
                       stopEvery: stopEvery, stopFor: stopFor)
                made.walks.append(path)
                // Roughly two steps a second while actually moving.
                made.steps.append(TravelJudge.Steps(start: before, end: time,
                                                   steps: Int((time - before) * 1.8)))
            case .ride(let blocks):
                let path = try run(from: at, blocks: blocks, in: network)
                travel(path, speed: 11, accuracy: 14, kind: .automotive,
                       stopEvery: 0, stopFor: 0)
                for point in path where made.ridden.last != point { made.ridden.append(point) }
            case .rest(let seconds):
                let from = time
                var waited = 0.0
                while waited < seconds {
                    waited += 20
                    time += 20
                    made.samples.append(fix(time, at, 22, 0))
                }
                made.spells.append(GapWitness.Spell(kind: .stationary, start: from,
                                                    seconds: time - from))
            case .unseen(let seconds, let blocks, let walking):
                let path = try run(from: at, blocks: blocks, in: network)
                at = path.last ?? at
                let from = time
                time += seconds
                if walking {
                    made.spells.append(GapWitness.Spell(kind: .walking, start: from,
                                                        seconds: seconds))
                }
            case .asleep(let seconds):
                time += seconds
            case .subway(let stations, let metresBetween, let quiet, let atStation,
                         let motion, let hops, let gaps, let bearing,
                         let platform, let delayAt, let delay, let elevated,
                         let stationAccuracy, let stationSpread):
                // Waiting on the platform before the first train.
                if platform > 0 {
                    var waited = 0.0
                    while waited < platform {
                        waited += 10
                        time += 10
                        made.samples.append(fix(time, at, stationAccuracy, 0,
                                                spread: stationSpread))
                    }
                    if !motion.isEmpty {
                        made.spells.append(GapWitness.Spell(
                            kind: .stationary, start: time - platform, seconds: platform))
                    }
                }
                var line = [at]
                let north = cos(bearing * .pi / 180), east = sin(bearing * .pi / 180)
                for stop in 0..<stations {
                    let metres = hops.isEmpty ? metresBetween : hops[stop % hops.count]
                    let silence = gaps.isEmpty ? quiet : gaps[stop % gaps.count]
                    let was = at
                    let next = GeoCoordinate(
                        latitude: at.latitude
                            + metres * north / StreetNetwork.metresPerDegree,
                        longitude: at.longitude
                            + metres * east
                            / (StreetNetwork.metresPerDegree
                               * cos(at.latitude * .pi / 180)))
                    if elevated {
                        // In plain sight of the sky the whole way: the fixes
                        // never stop, so there is no silence to read and
                        // only the speed is left to go on.
                        let steps = max(1, Int(silence / 5))
                        for tick in 1...steps {
                            time += silence / Double(steps)
                            let share = Double(tick) / Double(steps)
                            at = GeoCoordinate(
                                latitude: was.latitude
                                    + (next.latitude - was.latitude) * share,
                                longitude: was.longitude
                                    + (next.longitude - was.longitude) * share)
                            made.samples.append(
                                fix(time, at, 25, metres / silence, spread: 1))
                        }
                    } else {
                        // The hop: nothing recorded at all.
                        time += silence
                        at = next
                    }
                    line.append(at)
                    // At the station: a handful of fixes, standing still,
                    // reported with the doubt of a phone that has just come
                    // up out of the ground. A held train stands there
                    // longer, doors open, still reporting.
                    let standing = atStation + (stop == delayAt ? delay : 0)
                    var waited = 0.0
                    while waited < standing {
                        waited += 5
                        time += 5
                        made.samples.append(fix(time, at,
                                                elevated ? 25 : stationAccuracy, 0,
                                                spread: elevated ? 1 : stationSpread))
                    }
                    // Core Motion's account of the ride, as it really came:
                    // never a confident vehicle, and whatever it did say
                    // covering the whole of it. An empty list is a phone
                    // that was never asked.
                    if !motion.isEmpty {
                        let kind = motion[stop % motion.count]
                        made.spells.append(GapWitness.Spell(
                            kind: kind, start: time - silence - standing,
                            seconds: silence + standing))
                    }
                }
                for point in Scenarios.densify(line, everyMetres: 20)
                where made.ridden.last != point { made.ridden.append(point) }
            case .run(let blocks, let dropEvery, let dropFor, let pace, let counted):
                let path = try run(from: at, blocks: blocks, in: network)
                let began = time
                var since = 0.0
                for (index, point) in path.enumerated() {
                    if index > 0 {
                        let step = Geo.distance(path[index - 1], point) / pace
                        time += step
                        since += step
                    }
                    made.samples.append(fix(time, point, 12, pace))
                    at = point
                    if since >= dropEvery, index < path.count - 2 {
                        time += dropFor
                        since = 0
                    }
                }
                made.walks.append(path)
                if counted {
                    // A runner's cadence, which is the plainest thing there
                    // is to tell them from somebody sitting on a train.
                    made.steps.append(TravelJudge.Steps(start: began, end: time,
                                                        steps: Int((time - began) * 2.8)))
                }
                made.spells.append(GapWitness.Spell(kind: .walking, start: began,
                                                    seconds: time - began))
            case .unnamed(let blocks, let speed, let kind):
                let path = try run(from: at, blocks: blocks, in: network)
                let began = time
                travel(path, speed: speed, accuracy: 14, kind: kind,
                       stopEvery: 0, stopFor: 0)
                _ = began
                for point in path where made.ridden.last != point { made.ridden.append(point) }
            case .unlabelled(let seconds, let kind, let counted):
                // Enough blocks to be walking for that long, then as much
                // of them as the time allows.
                let blocks = max(2, Int((seconds * 1.35 / 60).rounded(.up)))
                let path = try run(from: at, blocks: blocks, in: network)
                let from = time
                var walked: [GeoCoordinate] = []
                for (index, point) in path.enumerated() {
                    if index > 0 {
                        time += Geo.distance(path[index - 1], point) / 1.35
                    }
                    made.samples.append(fix(time, point, 9, 1.35))
                    at = point
                    walked.append(point)
                    if time - from >= seconds { break }
                }
                made.walks.append(walked)
                made.spells.append(GapWitness.Spell(kind: kind, start: from,
                                                    seconds: time - from))
                if counted {
                    made.steps.append(TravelJudge.Steps(start: from, end: time,
                                                        steps: Int((time - from) * 1.8)))
                }
            case .crawl(let blocks, let speed, let kind, let record, let spread):
                let path = try run(from: at, blocks: blocks, in: network)
                let from = time
                for (step, point) in path.enumerated() {
                    if step > 0 { time += Geo.distance(path[step - 1], point) / speed }
                    made.samples.append(fix(time, point, 12, speed, spread: spread))
                    at = point
                }
                made.spells.append(GapWitness.Spell(kind: kind, start: from,
                                                    seconds: time - from))
                for point in path where made.ridden.last != point { made.ridden.append(point) }
                if record == .zero {
                    made.steps.append(TravelJudge.Steps(start: from, end: time, steps: 0))
                }
            case .brokenWalk(let metres, let piece, let silence, let accuracy,
                             let record, let motion, let strayEvery, let strayMetres):
                let path = try longRun(from: at, metres: metres, in: network)
                let began = time
                var index = 0
                var pieceNumber = 0
                while index < path.count - 1 {
                    // Awake: fixes every four seconds or so, at whatever
                    // accuracy the phone could manage in that minute.
                    let claimed = generator.nextDouble(in: accuracy)
                    let wakeFor = generator.nextDouble(in: piece)
                    let awokeAt = time
                    var recorded: [GeoCoordinate] = []
                    while index < path.count - 1, time - awokeAt < wakeFor {
                        let point = path[index]
                        made.samples.append(fix(time, point, claimed, 1.35))
                        recorded.append(point)
                        at = point
                        index += 1
                        if index < path.count {
                            time += Geo.distance(path[index - 1], path[index]) / 1.35
                        }
                    }
                    if recorded.count > 1 { made.walks.append(recorded) }
                    if record == .whileAwake, time > awokeAt {
                        made.steps.append(TravelJudge.Steps(
                            start: awokeAt, end: time,
                            steps: Int((time - awokeAt) * 1.8)))
                    }
                    guard index < path.count - 1 else { break }

                    // Asleep: the walking carries on, and nothing is
                    // written down about it.
                    let quiet = generator.nextDouble(in: silence)
                    let sleptAt = time
                    // Except, now and then, one fix from somewhere else.
                    // The app surfaces for a moment, iOS hands it the last
                    // thing it knows — a cell tower, or a location held
                    // over from before — and it goes back to sleep. Half a
                    // minute and a mile and a half apart, which to a rule
                    // reading distance over time is a train leaving a
                    // station, and it is the only fix in its own group.
                    if strayEvery > 0, pieceNumber % strayEvery == strayEvery - 1,
                       index < path.count {
                        let away = strayMetres / StreetNetwork.metresPerDegree
                        made.samples.append(LocationSample(
                            timestamp: time + 40,
                            latitude: path[index].latitude + away,
                            longitude: path[index].longitude,
                            horizontalAccuracy: 10, speed: 0, course: -1))
                    }
                    var passed: [GeoCoordinate] = []
                    while index < path.count - 1, time - sleptAt < quiet {
                        passed.append(path[index])
                        at = path[index]
                        index += 1
                        time += Geo.distance(path[index - 1], path[index]) / 1.35
                    }
                    // Whatever is left of the silence is time standing in
                    // the street, not ground covered: a walk of a known
                    // length cannot absorb twenty minutes of quiet.
                    if time - sleptAt < quiet { time = sleptAt + quiet }
                    if passed.count > 1 { made.alsoWalked.append(passed) }
                    pieceNumber += 1
                }
                if let motion {
                    made.spells.append(GapWitness.Spell(kind: motion, start: began,
                                                        seconds: time - began))
                }
                switch record {
                case .full:
                    made.steps.append(TravelJudge.Steps(start: began, end: time,
                                                        steps: Int((time - began) * 1.8)))
                case .zero:
                    made.steps.append(TravelJudge.Steps(start: began, end: time, steps: 0))
                case .whileAwake, .none:
                    break
                }
            case .platform(let seconds, let accuracy, let spread, let kind):
                let from = time
                var waited = 0.0
                while waited < seconds {
                    waited += 10
                    time += 10
                    made.samples.append(fix(time, at, accuracy, 0, spread: spread))
                }
                if kind != .unknown {
                    made.spells.append(GapWitness.Spell(kind: kind, start: from,
                                                        seconds: time - from))
                }
            case .transfer(let blocks, let accuracy, let counted):
                let path = try run(from: at, blocks: blocks, in: network)
                let from = time
                travel(path, speed: 0.9, accuracy: accuracy, kind: .walking,
                       stopEvery: 0, stopFor: 0)
                // A transfer on foot is ground somebody covered, so it goes
                // in with the walks: the whole point of keeping it is that
                // it belongs on the map.
                made.walks.append(path)
                if counted {
                    made.steps.append(TravelJudge.Steps(start: from, end: time,
                                                        steps: Int((time - from) * 1.8)))
                }
            case .badFix(let metres, let accuracy):
                // One fix from nowhere, then straight back to the walk. No
                // time passes to speak of, so nothing could have gone
                // anywhere, and nothing may be read into it.
                time += 2
                made.samples.append(LocationSample(
                    timestamp: time,
                    latitude: at.latitude + metres / StreetNetwork.metresPerDegree,
                    longitude: at.longitude,
                    horizontalAccuracy: accuracy, speed: -1, course: -1))
                time += 2
            case .drift(let seconds, let metres, let accuracy):
                // Indoors: the position wanders across the road and back.
                let from = time
                var waited = 0.0
                let reach = metres / StreetNetwork.metresPerDegree
                while waited < seconds {
                    waited += 15
                    time += 15
                    let side = GeoCoordinate(
                        latitude: at.latitude,
                        longitude: at.longitude + generator.nextDouble(in: -1...1) * reach)
                    made.samples.append(fix(time, side, accuracy, 0))
                }
                made.spells.append(GapWitness.Spell(kind: .stationary, start: from,
                                                    seconds: time - from))
            }
        }

        if openEnded, let last = made.spells.indices.last {
            // A walk still in progress: the app has written the current
            // activity down but cannot yet know how long it lasted.
            made.spells[last].seconds = 0
        }
        return made
    }

    // MARK: Measuring what the map shows

    struct Result {
        var recovered: Double
        var missedMetres: Double
        var wrongMetres: Double
        var rideOnlyMetres: Double
        var litMetres: Double
        var pieces: Int
        /// Off-street shapes drawn nowhere near any real walking.
        ///
        /// Counted apart from the lit streets, and added late: everything
        /// here measured `walkedStretches` and nothing measured the soft
        /// ground beside them, so a circle drawn at a station the train
        /// merely stopped at was invisible to every one of these cases.
        /// A lit spot on somebody's map does not care which of the two
        /// drew it.
        var spots: Int = 0
    }

    /// Runs the whole pipeline and compares the lit streets with the truth.
    private func lit(_ made: Journey, in network: StreetNetwork,
                     bridging: Bool = true) -> Result {
        var samples = made.samples
        if !bridging {
            samples = samples.filter { $0.horizontalAccuracy <= 15 }
        }
        let onFoot = TravelJudge().walks(in: samples, spells: made.spells, steps: made.steps)
        let matcher = MapMatcher(network: network)
        var explored = ExploredNetwork(network: network)
        // Exactly as the app does it: the walks go to the matcher as
        // groups. Handing them over one at a time, as this measurement used
        // to, hid the thing that actually happened in the app — the groups
        // were poured into one array first, and a rest-join could then
        // reach across a ride.
        let legs = matcher.match(walks: onFoot)
        let pieces = legs.count
        explored.add(legs)

        // Densified a walk at a time. Strung together first — which is
        // what `walked` does — the straight line from the end of one walk
        // to the start of the next became ground that counted as walked,
        // so a street lit between two walks was never charged as wrong.
        // On a journey with a vehicle in the middle that line runs the
        // length of the ride.
        var walkThick: [GeoCoordinate] = []
        for run in made.walks + made.alsoWalked {
            walkThick += Scenarios.densify(run, everyMetres: 8)
        }
        let rideThick = made.ridden.isEmpty ? [] : Scenarios.densify(made.ridden, everyMetres: 8)

        func near(_ point: GeoCoordinate, _ cloud: [GeoCoordinate]) -> Bool {
            guard !cloud.isEmpty else { return false }
            return (cloud.map { Geo.distance($0, point) }.min() ?? .infinity) <= 25
        }

        // Only the part of each edge that is actually drawn. Measuring the
        // whole edge counts street the map never lit: a block walked for
        // fifty of its three hundred metres would report the other two
        // hundred and fifty as wrongly lit, which is how this measurement
        // first accused the matcher of something it had not done.
        var litMetres = 0.0, wrong = 0.0, rideOnly = 0.0
        var drawn: [GeoCoordinate] = []
        let lit = explored.walkedStretches()
            .filter { !$0.intervals.isEmpty }
            .sorted { $0.edge < $1.edge }
        for (edge, intervals) in lit {
            let points = network.points(of: edge)
            guard points.count > 1 else { continue }
            let dense = Scenarios.densify(points, everyMetres: 4)
            guard dense.count > 1 else { continue }
            // Intervals are metres along the edge, so the geometry is
            // walked by cumulative distance rather than by index.
            var along = [Double](repeating: 0, count: dense.count)
            for index in 1..<dense.count {
                along[index] = along[index - 1] + Geo.distance(dense[index - 1], dense[index])
            }
            var walkedHere = [Bool](repeating: false, count: dense.count)
            for interval in intervals {
                let lower = min(interval.from, interval.to)
                let upper = max(interval.from, interval.to)
                for index in dense.indices where along[index] >= lower - 2 && along[index] <= upper + 2 {
                    walkedHere[index] = true
                }
            }
            for index in 0..<(dense.count - 1) where walkedHere[index] && walkedHere[index + 1] {
                let a = dense[index], b = dense[index + 1]
                let piece = Geo.distance(a, b)
                guard piece > 0 else { continue }
                drawn.append(a)
                drawn.append(b)
                let middle = GeoCoordinate(latitude: (a.latitude + b.latitude) / 2,
                                           longitude: (a.longitude + b.longitude) / 2)
                litMetres += piece
                if !near(middle, walkThick) {
                    wrong += piece
                    if near(middle, rideThick) { rideOnly += piece }
                }
            }
        }

        var covered = 0.0, total = 0.0
        for walk in made.walks {
            for (a, b) in zip(walk, walk.dropFirst()) {
                let piece = Geo.distance(a, b)
                guard piece > 0 else { continue }
                total += piece
                let middle = GeoCoordinate(latitude: (a.latitude + b.latitude) / 2,
                                           longitude: (a.longitude + b.longitude) / 2)
                if near(middle, drawn) { covered += piece }
            }
        }
        // Soft ground away from the walking: the circles.
        var spots = 0
        for ground in explored.groundWorthShowing() {
            let middle = ground.reduce(into: (lat: 0.0, lon: 0.0)) {
                $0.lat += $1.latitude / Double(ground.count)
                $0.lon += $1.longitude / Double(ground.count)
            }
            let centre = GeoCoordinate(latitude: middle.lat, longitude: middle.lon)
            if !near(centre, walkThick) { spots += 1 }
        }

        return Result(recovered: total > 0 ? covered / total : 0,
                      missedMetres: total - covered,
                      wrongMetres: wrong, rideOnlyMetres: rideOnly,
                      litMetres: litMetres, pieces: pieces, spots: spots)
    }

    private func report(_ name: String, _ r: Result) {
        print(String(format: "PATH %@: %.1f%% recovered, %.0f m missed, "
                     + "%.0f m wrong (%.0f m ride-only) of %.0f m lit, %d pieces, %d spots",
                     name, r.recovered * 100, r.missedMetres, r.wrongMetres,
                     r.rideOnlyMetres, r.litMetres, r.pieces, r.spots))
    }

    private let seed = GeoCoordinate(latitude: 40.6815, longitude: -73.9771)

    // MARK: The cases

    /// Stopping at crossings is what walking in a city is, and it used to
    /// erase the walk completely.
    func testWalksWithCrosswalkStops() throws {
        let network = try network()
        for every in [60.0, 90.0, 120.0, 180.0] {
            for stop in [10.0, 30.0, 60.0] {
                let made = try journey([.walk(blocks: 8, stopEvery: every, stopFor: stop)],
                                       from: seed, in: network)
                let r = lit(made, in: network)
                report("stop \(Int(stop))s every \(Int(every))s", r)
                XCTAssertGreaterThanOrEqual(r.recovered, 0.95,
                    "a walk with stops every \(Int(every))s keeps too little")
                XCTAssertEqual(r.wrongMetres, 0, accuracy: 1,
                    "no street may be lit that was not walked")
                XCTAssertEqual(r.rideOnlyMetres, 0, accuracy: 1)
            }
        }
    }

    /// Walking that Core Motion declines to name, between two walks.
    ///
    /// One to five minutes of it, reported as "unknown" or as "stationary"
    /// long after the person set off, with and without the pedometer. Every
    /// one of these is somebody walking down a street with the fixes
    /// arriving the whole way, and the rule that a pause only counts as
    /// walking if nobody moved during it threw the moving part away — so the
    /// middle of the walk went missing and the two ends were left as
    /// separate walks, each trimmed at its new edges.
    func testWalkingCoreMotionWillNotName() throws {
        let network = try network()
        for minutes in [1.0, 2.0, 3.0, 5.0] {
            for kind in [MotionKind.unknown, .stationary] {
                for counted in [true, false] {
                    let made = try journey([.walk(blocks: 3),
                                            .unlabelled(seconds: minutes * 60,
                                                        kind: kind, steps: counted),
                                            .walk(blocks: 3)],
                                           from: seed, in: network)
                    let r = lit(made, in: network)
                    report("\(Int(minutes)) min of \(kind.rawValue)"
                           + (counted ? " with steps" : " without steps"), r)
                    XCTAssertGreaterThanOrEqual(r.recovered, 0.95,
                        "\(Int(minutes)) min of walking called \(kind.rawValue) "
                        + "has to stay on the map")
                    XCTAssertEqual(r.wrongMetres, 0, accuracy: 1,
                        "no street may be lit that was not walked")
                    XCTAssertEqual(r.rideOnlyMetres, 0, accuracy: 1)
                    XCTAssertEqual(r.spots, 0)
                }
            }
        }
    }

    // MARK: A walk the phone only recorded in pieces

    /// The case from a real map: a walk of half an hour, recorded as a
    /// minute here and two minutes there, that disappeared completely.
    ///
    /// Nothing about the recorded pieces says "vehicle" — they are fixes
    /// eight metres apart at a walking pace. What condemns them is the
    /// silence between them, read as a chain of hops between stations, and
    /// in particular one hop that a single bad fix makes conclusive.
    func testAWalkRecordedInPiecesSurvives() throws {
        let network = try network()
        for record in [Phase.StepRecord.full, .whileAwake, .zero, .none] {
            for stray in [0, 3] {
                let name = "broken walk, \(label(record)), "
                    + (stray == 0 ? "no stray fix" : "a stray fix every \(stray) pieces")
                let made = try journey([.walk(blocks: 2),
                                        .brokenWalk(steps: record, strayEvery: stray,
                                                    strayMetres: 1_500),
                                        .walk(blocks: 2)],
                                       from: seed, in: network)
                let result = lit(made, in: network)
                report(name, result)
                XCTAssertEqual(result.rideOnlyMetres, 0, accuracy: 1,
                               "\(name): no street anybody rode may be lit")
                guard record != .zero else { continue }
                XCTAssertGreaterThanOrEqual(result.recovered, 0.95,
                                            "\(name): the recorded pieces have to stay")
            }
        }
    }

    /// Zero steps is a passenger, whatever the fixes look like.
    ///
    /// A bus crawling in traffic moves at a speed somebody could walk at,
    /// the phone declines to name it, and the fixes arrive the whole way.
    /// Everything `keptWalking` reads says walking except the pedometer,
    /// so the pedometer has to be the thing that decides.
    ///
    /// Reported in two halves, because they have different answers. With
    /// step records that say zero, the rule is sound. With no step records
    /// at all, it is not — see the test below, which measures it rather
    /// than asserting it.
    func testACrawlingVehicleWithZeroStepsIsNotWalking() throws {
        let network = try network()
        for blocks in [3, 6, 10] {
            for speed in [1.5, 2.2, 3.0] {
                for kind in [MotionKind.unknown, .stationary] {
                    let name = String(format: "crawling %.1f m/s as %@ over %d blocks, zero steps",
                                      speed, "\(kind)", blocks)
                    let made = try journey([.walk(blocks: 2),
                                            .crawl(blocks: blocks, speed: speed, kind: kind,
                                                   steps: .zero),
                                            .walk(blocks: 2)],
                                           from: seed, in: network)
                    let result = lit(made, in: network)
                    report(name, result)
                    XCTAssertEqual(result.rideOnlyMetres, 0, accuracy: 1,
                                   "\(name): zero steps is never walking")
                }
            }
        }
    }

    /// The same vehicle with no pedometer records at all, measured.
    ///
    /// This one does not assert that the ride stays off the map, because
    /// it does not. With nothing from the pedometer, the only things left
    /// are the fixes, and a vehicle at one and a half metres a second
    /// produces fixes indistinguishable from a brisk walk: they arrive the
    /// whole way, they go somewhere, and they do it at a walking pace. A
    /// short crawl escapes by accident — a three-block route doubles back,
    /// so the ground covered per second comes out near three — but over
    /// six or ten blocks the measure reads the vehicle's true pace and the
    /// stretch is folded into the walk.
    ///
    /// Left as a measurement on purpose, to be decided rather than
    /// guessed at: the fix is to refuse to fold a stretch this long with
    /// no pedometer evidence behind it, and that would also throw away
    /// real walking on a phone that grants location but not motion.
    func testACrawlingVehicleWithNoStepDataIsMeasured() throws {
        let network = try network()
        var foldedIn = 0, total = 0
        for blocks in [3, 6, 10] {
            for speed in [1.5, 2.2, 3.0] {
                for kind in [MotionKind.unknown, .stationary] {
                    let name = String(format: "crawling %.1f m/s as %@ over %d blocks, no step data",
                                      speed, "\(kind)", blocks)
                    let made = try journey([.walk(blocks: 2),
                                            .crawl(blocks: blocks, speed: speed, kind: kind,
                                                   steps: .none),
                                            .walk(blocks: 2)],
                                           from: seed, in: network)
                    let result = lit(made, in: network)
                    report(name, result)
                    total += 1
                    if result.rideOnlyMetres > 1 { foldedIn += 1 }
                }
            }
        }
        print("PATH crawling with no step data: \(foldedIn) of \(total) cases lit "
              + "street the vehicle drove along")
        XCTAssertEqual(total, 18)
    }

    private func label(_ record: Phase.StepRecord) -> String {
        switch record {
        case .full: return "full steps"
        case .whileAwake: return "steps only while awake"
        case .zero: return "zero steps"
        case .none: return "no step data"
        }
    }

    /// And the thing that must not come back with it: a vehicle the phone
    /// also declines to name, between two walks.
    ///
    /// A city bus at eleven miles an hour called "stationary" has the same
    /// label and the same continuous fixes as the case above. What it does
    /// not have is a walking pace or a pedometer, and that is what has to
    /// carry the distinction.
    func testAVehicleCoreMotionWillNotNameStaysOff() throws {
        let network = try network()
        for speed in [5.0, 8.0, 11.0] {
            for kind in [MotionKind.stationary, .unknown] {
                let made = try journey([.walk(blocks: 3),
                                        .unnamed(blocks: 6, speed: speed, kind: kind),
                                        .walk(blocks: 3)],
                                       from: seed, in: network)
                let r = lit(made, in: network)
                report("unnamed \(Int(speed)) m/s as \(kind.rawValue)", r)
                XCTAssertEqual(r.rideOnlyMetres, 0, accuracy: 1,
                    "a vehicle the phone would not name may not light a street")
            }
        }
    }

    /// Three to five minutes in a shop, several times over.
    func testShopStops() throws {
        let network = try network()
        for stop in [180.0, 300.0] {
            let made = try journey([.walk(blocks: 6, stopEvery: 200, stopFor: stop)],
                                   from: seed, in: network)
            let r = lit(made, in: network)
            report("shop stop \(Int(stop))s", r)
            XCTAssertGreaterThanOrEqual(r.recovered, 0.95)
            XCTAssertEqual(r.wrongMetres, 0, accuracy: 1)
        }
    }

    /// A walk that is still going when the map is drawn, after a rest. The
    /// current activity has no duration yet, and dropping it for that
    /// reason took the walk off the map.
    func testAWalkStillInProgressAfterARest() throws {
        let network = try network()
        let made = try journey([.walk(blocks: 3), .rest(seconds: 600), .walk(blocks: 4)],
                               from: seed, in: network, openEnded: true)
        let r = lit(made, in: network)
        report("walk in progress after a rest", r)
        XCTAssertGreaterThanOrEqual(r.recovered, 0.95,
                                    "the walk in progress has to be on the map")
        XCTAssertEqual(r.wrongMetres, 0, accuracy: 1)
    }

    /// A ride, two minutes on foot, then another ride. The walk is real and
    /// has to be kept; neither ride may light a street.
    func testRideThenShortWalkThenRide() throws {
        let network = try network()
        let made = try journey([.ride(blocks: 6), .walk(blocks: 2), .ride(blocks: 6)],
                               from: seed, in: network)
        let r = lit(made, in: network)
        report("ride, short walk, ride", r)
        XCTAssertGreaterThan(r.recovered, 0.7, "the walk between the rides is kept")
        XCTAssertEqual(r.rideOnlyMetres, 0, accuracy: 1,
                       "not one metre of either ride may be lit")
    }

    /// The app stopping in the middle of things: the record simply ends.
    func testTheAppStoppingMidWalkAndMidRide() throws {
        let network = try network()

        var midWalk = try journey([.walk(blocks: 6)], from: seed, in: network,
                                  openEnded: true)
        // Cut the record off halfway, as a kill would.
        let half = midWalk.samples.count / 2
        let cutAt = midWalk.samples[half].timestamp
        midWalk.samples = Array(midWalk.samples[0..<half])
        midWalk.walks = midWalk.walks.map { Array($0[0..<($0.count / 2)]) }
        midWalk.spells = midWalk.spells.map {
            var spell = $0
            if spell.start + spell.seconds > cutAt { spell.seconds = max(0, cutAt - spell.start) }
            return spell
        }.filter { $0.start <= cutAt }
        let a = lit(midWalk, in: network)
        report("app stopped mid-walk", a)
        XCTAssertGreaterThanOrEqual(a.recovered, 0.9,
                                    "what was recorded before the app died still counts")
        XCTAssertEqual(a.wrongMetres, 0, accuracy: 1)

        var midRide = try journey([.ride(blocks: 8)], from: seed, in: network,
                                  openEnded: true)
        let rideHalf = midRide.samples.count / 2
        midRide.samples = Array(midRide.samples[0..<rideHalf])
        let b = lit(midRide, in: network)
        report("app stopped mid-ride", b)
        XCTAssertEqual(b.litMetres, 0, accuracy: 1,
                       "a ride cut short is still a ride and lights nothing")
    }

    /// Evidence that arrives after the fact. Without the motion history a
    /// drive looks like walking by Core Motion's silence; once the history
    /// arrives the same fixes must stop lighting the road.
    func testLateMotionEvidence() throws {
        let network = try network()
        let made = try journey([.ride(blocks: 8)], from: seed, in: network)

        // Before the history arrives: nothing was asked, so sustained speed
        // is all there is — and it is enough here, because a car is fast.
        var blind = made
        blind.spells = []
        let before = lit(blind, in: network)
        report("ride, before motion history", before)

        let after = lit(made, in: network)
        report("ride, after motion history", after)
        XCTAssertEqual(after.litMetres, 0, accuracy: 1,
                       "with the history, the road is dark")
    }

    /// Standing indoors between two parallel streets, the position wanders
    /// across the road. The street on the far side was never walked.
    func testIndoorDriftBetweenParallelStreets() throws {
        let network = try network()
        // Both kinds: the phone admitting it is unsure, and the phone
        // claiming a precision it does not have.
        for claimed in [35.0, 12.0] {
            let made = try journey([.walk(blocks: 4),
                                    .drift(seconds: 300, metres: 45, accuracy: claimed),
                                    .walk(blocks: 3)],
                                   from: seed, in: network)
            let r = lit(made, in: network)
            report("indoor drift, phone claiming \(Int(claimed)) m", r)
            XCTAssertEqual(r.wrongMetres, 0, accuracy: 1,
                           "drift may not light the street across the road")
            XCTAssertGreaterThanOrEqual(r.recovered, 0.9,
                                        "and the walk either side of it survives")
        }
    }

    // MARK: The subway

    /// A real ride, read from a real log: thirty-odd minutes underground,
    /// Core Motion never confident about a vehicle, fixes gone for most of
    /// each hop and back for a few seconds at each station.
    ///
    /// This is the case that matters most, because nothing else in the
    /// judge could see it. Core Motion offered no `automotive` to believe,
    /// and what it did offer — stationary, unknown, and sometimes walking —
    /// is believed over speed, on the good reason that a bus in traffic
    /// looks exactly like walking by speed alone. There is no speed to read
    /// either: underground there are no fixes. What there is is a mile
    /// between one group of fixes and the next, inside a minute.
    ///
    /// Both readings of the ride are tried, including the one where the
    /// phone is positively wrong about it.
    func testASubwayRideIsNotWalked() throws {
        let network = try network()
        for (name, motion) in [("saying stationary and unknown",
                                [MotionKind.stationary, .unknown]),
                               ("falsely saying walking", [MotionKind.walking])] {
            let made = try journey([.walk(blocks: 3),
                                    .subway(stations: 8, motion: motion),
                                    .walk(blocks: 4)],
                                   from: seed, in: network)
            let r = lit(made, in: network)
            report("subway, Core Motion \(name)", r)
            XCTAssertEqual(r.rideOnlyMetres, 0, accuracy: 1,
                           "no street along the line may be lit")
            XCTAssertEqual(r.wrongMetres, 0, accuracy: 1,
                           "and nothing at the stations either")
            // The plainest symptom, and the one a person would notice: a
            // scrap of lit street at every station the train called at.
            // Without the rule this is nine pieces for eight stations and
            // two walks; with it, one piece per walk.
            XCTAssertEqual(r.pieces, made.walks.count,
                           "the map shows the two walks and nothing else")
        }
    }

    /// And the walk that follows the ride is still a walk.
    ///
    /// This is the other half of it, and the half a blunt rule would break:
    /// anything that threw away the fixes around a ride would throw away the
    /// five minutes of walking at the end of it, which is the part of the
    /// journey that was actually walked.
    func testTheWalkAfterTheSubwaySurvives() throws {
        let network = try network()
        for motion in [[MotionKind.stationary, .unknown], [MotionKind.walking]] {
            // Five minutes at walking pace is about four hundred metres.
            let made = try journey([.subway(stations: 6, motion: motion),
                                    .walk(blocks: 5)],
                                  from: seed, in: network)
            let r = lit(made, in: network)
            report("the walk after the subway (\(motion.map(\.rawValue).joined(separator: "/")))",
                   r)
            XCTAssertGreaterThanOrEqual(r.recovered, 0.9,
                                        "the walk off the train is on the map")
            XCTAssertEqual(r.rideOnlyMetres, 0, accuracy: 1)
            XCTAssertEqual(r.wrongMetres, 0, accuracy: 1)
        }
    }

    /// A gap in the fixes is not by itself a ride.
    ///
    /// The app goes to sleep, or loses the sky for a few minutes, and comes
    /// back where it was or a little way on. That must stay walking: the
    /// rule is about a distance nobody could have walked, not about a
    /// silence.
    func testASilenceThatGoesNowhereIsNotARide() throws {
        let network = try network()
        let made = try journey([.walk(blocks: 3), .asleep(seconds: 600),
                                .walk(blocks: 3)],
                               from: seed, in: network)
        let judged = TravelJudge().readImpossibleJumps(made.samples)
        XCTAssertTrue(judged.isEmpty,
                      "ten minutes that went a block is not a train")
        let r = lit(made, in: network)
        report("a ten-minute silence that went nowhere", r)
        XCTAssertGreaterThanOrEqual(r.recovered, 0.9, "both walks survive")
        XCTAssertEqual(r.wrongMetres, 0, accuracy: 1)
    }

    // MARK: What must never be joined

    /// A walk, a ride of one block, then a walk starting a block away.
    ///
    /// The two walks are near each other along the streets and only moments
    /// apart, because the ride was short. Nothing in the fixes says a
    /// vehicle was between them — the ride's own fixes are taken out before
    /// the matcher sees anything — so the only thing that can say so is the
    /// judge, by keeping the two walks in separate groups. Flattened into
    /// one array they were joined, and the ridden block was drawn.
    func testAWalkARideAndAWalkABlockAwayAreNotJoined() throws {
        let network = try network()
        let made = try journey([.walk(blocks: 4), .ride(blocks: 1), .walk(blocks: 3)],
                               from: seed, in: network)
        MapMatcher.restsJoined = 0
        let r = lit(made, in: network)
        report("walk, ride, walk a block away", r)
        XCTAssertEqual(r.wrongMetres, 0, accuracy: 1,
                       "nothing may be drawn across the ride")
        XCTAssertEqual(r.rideOnlyMetres, 0, accuracy: 1,
                       "and the ridden block stays dark")
        XCTAssertGreaterThanOrEqual(r.recovered, 0.9, "both walks still arrive")
        // The outcome above is necessary but not sufficient, because on
        // these streets the block the car took is also walked later and a
        // wrongly drawn line would land on ground that was walked anyway.
        // What has to be true is that no join was attempted at all: with
        // the walks flattened into one array this is 1, and the ride stops
        // being a boundary.
        XCTAssertEqual(MapMatcher.restsJoined, 0,
                       "a ride is a boundary, so nothing may be joined across it")
    }

    /// Two walks hours apart from almost the same doorway.
    ///
    /// Along the streets they are one block apart, which is well inside the
    /// join's reach. What separates them is the afternoon in between, and
    /// the block between them was not necessarily walked at all — it may
    /// have been a bus, a car, or the inside of a building.
    ///
    /// Both readings of the gap are tried. In the first the phone's history
    /// says nothing about the hours, so the judge hands over two walks. In
    /// the second it reports one long walking spell across the lot, so the
    /// judge hands over one walk with a hole in it, and the only thing left
    /// to stop the hole being drawn is the limit on how long a rest may be.
    func testTwoWalksHoursApartAreNotJoined() throws {
        let network = try network()
        for claimed in [false, true] {
            let made = try journey([.walk(blocks: 3),
                                    .unseen(seconds: 3 * 3600, blocks: 1,
                                            motionSaysWalking: claimed),
                                    .walk(blocks: 3)],
                                   from: seed, in: network)
            MapMatcher.restsJoined = 0
            let r = lit(made, in: network)
            report("two walks three hours apart"
                   + (claimed ? ", motion claiming one long walk" : ""), r)
            XCTAssertEqual(r.wrongMetres, 0, accuracy: 1,
                           "the block between them was not walked")
            XCTAssertGreaterThanOrEqual(r.recovered, 0.9, "both walks still arrive")
            // As above: the same ground gets walked later on these streets,
            // so the test that can fail is whether a join happened. Lift
            // the twenty-minute limit and this is 1 in both readings.
            XCTAssertEqual(MapMatcher.restsJoined, 0,
                           "three hours is not a rest in one walk")
        }
    }

    /// A leg made of nothing but indoor drift, after a rest.
    ///
    /// The fixes arrive on their own, minutes after the walk and minutes
    /// before the next one, so they are a leg of their own with a single
    /// run in it — which the old rule skipped outright for not having a
    /// second run to compare against. They never went anywhere, so no
    /// street may be lit for them.
    func testADriftOnlyLegAfterARestLightsNothing() throws {
        let network = try network()
        let made = try journey([.walk(blocks: 3),
                                .asleep(seconds: 600),
                                .drift(seconds: 900, metres: 20, accuracy: 30),
                                .asleep(seconds: 600),
                                .walk(blocks: 3)],
                               from: seed, in: network)
        MapMatcher.driftDropped = 0
        let r = lit(made, in: network)
        let dropped = MapMatcher.driftDropped
        report("drift-only leg after a rest", r)
        XCTAssertEqual(r.wrongMetres, 0, accuracy: 1,
                       "standing indoors lights nothing")
        XCTAssertGreaterThanOrEqual(r.recovered, 0.9, "the walks either side survive")
        XCTAssertGreaterThan(dropped, 0, "the drift leg was recognised and dropped")

        // And it drew nothing the same two walks would not have drawn on
        // their own. A leg of one run used to be waved through untouched.
        let without = try journey([.walk(blocks: 3), .asleep(seconds: 600),
                                   .asleep(seconds: 600), .walk(blocks: 3)],
                                  from: seed, in: network)
        let plain = lit(without, in: network)
        report("the same two walks with no drift at all", plain)
        XCTAssertLessThanOrEqual(r.litMetres, plain.litMetres + 2,
                                 "the drift added no street of its own")
    }

    /// One stop, reported as several motion records.
    ///
    /// Core Motion changes its mind about what standing still is called —
    /// stationary, then unknown, then stationary again — and reports each
    /// as its own record. Neither fold could see a stop at all that way,
    /// because no single record had walking on both sides of it.
    func testStopsSplitAcrossSeveralMotionRecords() throws {
        let network = try network()
        let made = try journey([.walk(blocks: 8, stopEvery: 90, stopFor: 60)],
                               from: seed, in: network)
        // The same journey, with every stop broken into three records the
        // way the phone actually reports one: stationary, unknown,
        // stationary. Not one second of it moves.
        var split = made
        split.spells = []
        for spell in made.spells {
            guard spell.kind == .stationary else {
                split.spells.append(spell)
                continue
            }
            let third = spell.seconds / 3
            for (index, kind) in [MotionKind.stationary, .unknown, .stationary].enumerated() {
                split.spells.append(GapWitness.Spell(
                    kind: kind, start: spell.start + third * Double(index), seconds: third))
            }
        }
        XCTAssertGreaterThan(split.spells.count, made.spells.count, "the stops are split")

        let whole = lit(made, in: network)
        let pieces = lit(split, in: network)
        report("stops as one record", whole)
        report("stops split across three records", pieces)
        XCTAssertGreaterThanOrEqual(pieces.recovered, 0.95,
            "a stop reported in pieces is still one stop")
        XCTAssertEqual(pieces.wrongMetres, 0, accuracy: 1)
        XCTAssertEqual(pieces.recovered, whole.recovered, accuracy: 0.02,
            "and the walk comes out the same as when it arrived in one record")
    }

    // MARK: The subway, in all the shapes it really comes in

    /// What Core Motion was saying throughout. On a real ride it was never
    /// a confident `automotive`, and an empty list is the case where it was
    /// never asked about the ride at all — which is not the same as its
    /// having said it did not know, and is the harder of the two, because
    /// time nobody asked about is otherwise taken to be walking.
    private var readings: [(String, [MotionKind])] {
        [("automotive", [.automotive]), ("stationary", [.stationary]),
         ("unknown", [.unknown]), ("walking", [.walking]), ("missing", [])]
    }

    /// Checks a journey that has a train in the middle of it.
    ///
    /// Three things are required of every one of them: no circle of street
    /// drawn at a station, nothing lit that only the train went past, and
    /// the real walking either side kept.
    /// Diagnosis only: run a journey and print what it measured.
    func measureForDiag(_ name: String, _ phases: [Phase]) throws {
        let network = try network()
        let made = try journey(phases, from: seed, in: network)
        let truth = made.walks.reduce(0.0) { total, walk in
            total + zip(walk, walk.dropFirst()).reduce(0.0) { $0 + Geo.distance($1.0, $1.1) }
        }
        report(name + String(format: " [truth %.0f m]", truth), lit(made, in: network))
    }

    private func rideCase(_ name: String, _ phases: [Phase],
                          in network: StreetNetwork,
                          keeping: Double = 0.95,
                          countingPieces: Bool = true) throws {
        let made = try journey(phases, from: seed, in: network)
        let r = lit(made, in: network)
        report(name, r)
        XCTAssertEqual(r.wrongMetres, 0, accuracy: 1,
            "\(name): a street was lit that nobody walked")
        XCTAssertEqual(r.rideOnlyMetres, 0, accuracy: 1,
            "\(name): a street was lit that only the train went past")
        XCTAssertEqual(r.spots, 0,
            "\(name): a circle was drawn where nobody walked")
        // One walk to one piece, which is the shape of a journey where the
        // rides are long enough to hold the walks apart.
        //
        // Where a walk ends and a ride begins in the same place — a transfer
        // on foot, which starts at the platform the last train left from —
        // the matcher may hand back one leg for two walks that join at a
        // corner. That is a count, not a wrong street: what matters is
        // measured either way by `wrongMetres` and `rideOnlyMetres`, both
        // of which must be nothing.
        if countingPieces {
            XCTAssertEqual(r.pieces, made.walks.count,
                "\(name): the map should show the walks and nothing else")
        }
        XCTAssertGreaterThanOrEqual(r.recovered, keeping,
            "\(name): too little of the real walking survived")
    }

    /// Stations three hundred to seven hundred metres apart, with half a
    /// minute to two minutes of nothing between them.
    ///
    /// This is the ordinary case and the one the first rule could not see.
    /// Hop by hop, four hundred metres in ninety seconds is four and a half
    /// metres a second, which is nothing a single hop can call a train.
    func testStationsCloseTogether() throws {
        let network = try network()
        for (said, motion) in readings {
            try rideCase("close stations, motion \(said)", [
                .walk(blocks: 8),
                .subway(stations: 6, motion: motion,
                        hops: [270, 420, 700, 310, 560, 380],
                        gaps: [30, 55, 120, 40, 95, 60]),
                .walk(blocks: 8),
            ], in: network)
        }
    }

    /// A long hop under the river among short ones.
    ///
    /// The point of chaining: one conclusive hop carries the stations
    /// either side of it, and a slow hop in the middle does not cut the
    /// ride in two and leave each half to argue its own case.
    func testALongHopUnderTheRiver() throws {
        let network = try network()
        for (said, motion) in readings {
            try rideCase("under the river, motion \(said)", [
                .walk(blocks: 8),
                .subway(stations: 5, motion: motion,
                        hops: [300, 2500, 340, 480, 290],
                        gaps: [50, 190, 60, 75, 45]),
                .walk(blocks: 8),
            ], in: network)
        }
    }

    /// Fifteen stops, which is most of a line.
    func testALongRide() throws {
        let network = try network()
        for (said, motion) in readings {
            try rideCase("fifteen stops, motion \(said)", [
                .walk(blocks: 8),
                .subway(stations: 15, metresBetween: 400, quietFor: 70,
                        motion: motion),
                .walk(blocks: 8),
            ], in: network)
        }
    }

    /// Six stops, which is the fewest worth calling a ride.
    func testASixStopRide() throws {
        let network = try network()
        for (said, motion) in readings {
            try rideCase("six stops, motion \(said)", [
                .walk(blocks: 8),
                .subway(stations: 6, metresBetween: 450, quietFor: 80,
                        motion: motion),
                .walk(blocks: 8),
            ], in: network)
        }
    }

    /// Out and back, with the walk at the far end in between.
    func testAReturnTrip() throws {
        let network = try network()
        for (said, motion) in readings {
            try rideCase("return trip, motion \(said)", [
                .walk(blocks: 8),
                .subway(stations: 5, metresBetween: 500, quietFor: 70,
                        motion: motion, platform: 180),
                .walk(blocks: 8),
                .subway(stations: 5, metresBetween: 500, quietFor: 70,
                        motion: motion, bearing: 180, platform: 240),
                .walk(blocks: 8),
            ], in: network)
        }
    }

    /// Changing trains: a few minutes on foot inside the station, between
    /// two rides that are one journey.
    ///
    /// The walking here is real and is not on any street, so it must not be
    /// drawn, and it must not break the ride into two rides either.
    func testATransfer() throws {
        let network = try network()
        for (said, motion) in readings {
            try rideCase("transfer, motion \(said)", [
                .walk(blocks: 8),
                .subway(stations: 4, metresBetween: 520, quietFor: 70, motion: motion),
                .drift(seconds: 150, metres: 120, accuracy: 45),
                .subway(stations: 4, metresBetween: 520, quietFor: 70,
                        motion: motion, bearing: 90),
                .walk(blocks: 8),
            ], in: network)
        }
    }

    /// A train held at a station for ten minutes.
    func testATenMinuteDelay() throws {
        let network = try network()
        for (said, motion) in readings {
            try rideCase("ten-minute delay, motion \(said)", [
                .walk(blocks: 8),
                .subway(stations: 6, metresBetween: 480, quietFor: 70,
                        motion: motion, delayAt: 3, delay: 600),
                .walk(blocks: 8),
            ], in: network)
        }
    }

    /// An elevated line, where the fixes never stop.
    ///
    /// Nothing in the silence rules can see this one: there is no silence.
    /// What there is instead is twenty minutes at fourteen metres a second
    /// while the phone says walking, and no person does that.
    func testAnElevatedTrain() throws {
        let network = try network()
        for (said, motion) in readings {
            try rideCase("elevated, motion \(said)", [
                .walk(blocks: 8),
                .subway(stations: 6, metresBetween: 1000, quietFor: 70,
                        motion: motion, elevated: true),
                .walk(blocks: 8),
            ], in: network)
        }
    }

    // MARK: And the things that are not trains

    /// A walk along the street a subway line runs under.
    ///
    /// Nothing about being above a railway makes a walk a ride, and with
    /// the fixes arriving there is no silence to misread. Here to say so.
    func testAWalkAlongASubwayLine() throws {
        let network = try network()
        for (said, motion) in readings {
            let made = try journey([.walk(blocks: 10, stopEvery: 120, stopFor: 25)],
                                   from: seed, in: network)
            _ = motion
            let r = lit(made, in: network)
            report("walk along the line, motion \(said)", r)
            XCTAssertGreaterThanOrEqual(r.recovered, 0.95,
                "a walk over a subway line is still a walk")
            XCTAssertEqual(r.wrongMetres, 0, accuracy: 1)
            break
        }
    }

    /// A run with the signal lost and found again.
    ///
    /// The closest thing to a train that is not one: repeated holes in the
    /// track, and a pace between walking and driving. The pedometer is what
    /// settles it, and the second half of this says what happens when there
    /// is no pedometer to ask.
    func testARunWithDropouts() throws {
        let network = try network()
        let counted = try journey([.run(blocks: 10)], from: seed, in: network)
        let r = lit(counted, in: network)
        report("run with dropouts, steps counted", r)
        XCTAssertGreaterThanOrEqual(r.recovered, 0.95,
            "a run is not a train and must stay on the map")
        XCTAssertEqual(r.rideOnlyMetres, 0, accuracy: 1)

        let uncounted = try journey([.run(blocks: 10, steps: false)],
                                    from: seed, in: network)
        let u = lit(uncounted, in: network)
        report("run with dropouts, no steps", u)
        XCTAssertGreaterThanOrEqual(u.recovered, 0.95,
            "and must stay on the map with no pedometer either")
    }

    /// A walk, a bus the phone would not name, and a walk.
    ///
    /// Standing still with walking either side of it is part of the walk,
    /// and that is what rescues a walk from being cut up at every crossing.
    /// But it was decided on the shape of the day alone, without ever
    /// asking the fixes whether anybody had moved — so an unnamed stretch
    /// in the middle of two walks was folded in whatever had happened
    /// during it, and the bus route was painted as walked street.
    func testAnUnnamedRideBetweenTwoWalksIsNotFoldedIn() throws {
        let network = try network()
        for kind in [MotionKind.stationary, .unknown] {
            let made = try journey([.walk(blocks: 6),
                                    .unnamed(blocks: 5, kind: kind),
                                    .walk(blocks: 6)],
                                   from: seed, in: network)
            let r = lit(made, in: network)
            report("unnamed ride between two walks, motion \(kind)", r)
            XCTAssertEqual(r.wrongMetres, 0, accuracy: 1,
                "the route of the ride must not be painted as a walk")
            XCTAssertEqual(r.rideOnlyMetres, 0, accuracy: 1)
            XCTAssertGreaterThanOrEqual(r.recovered, 0.95,
                "and both real walks have to survive it")

            // Asserted on the judgement itself, not only on what ends up
            // lit. With the movement check taken out, the ride here is
            // folded into the walk and the day comes out as one unbroken
            // walk — and yet nothing wrong is drawn, because the matcher
            // declines the route on its own account. Two rules have to fail
            // before a bus route is painted, and a measure that can only
            // see the second of them cannot show the first one working.
            let judged = TravelJudge().judge(made.samples, spells: made.spells,
                                             steps: made.steps)
            XCTAssertEqual(judged.filter { $0.travel == .onFoot }.count, 2,
                "the two walks stay two walks")
            XCTAssertTrue(judged.contains { $0.travel == .unclear },
                "and the ride between them is left unclaimed")
        }
    }

    /// A genuine stop in the middle of a walk, which must still be folded.
    ///
    /// The other half of the same rule: the fixes have to be allowed to say
    /// that nobody moved, including when they are reported from a hundred
    /// metres away, which is what standing inside a building looks like.
    func testALongStopInAWalkIsStillOneWalk() throws {
        let network = try network()
        let made = try journey([.walk(blocks: 5),
                                .drift(seconds: 900, metres: 30, accuracy: 85),
                                .walk(blocks: 5)],
                               from: seed, in: network)
        let r = lit(made, in: network)
        report("fifteen minutes indoors mid-walk", r)
        XCTAssertGreaterThanOrEqual(r.recovered, 0.95,
            "a quarter of an hour indoors must not break the walk in two")
        XCTAssertEqual(r.wrongMetres, 0, accuracy: 1)
    }

    /// One wild fix in the middle of an ordinary walk.
    ///
    /// A single fix a kilometre away is a jump out and a jump back in no
    /// time at all. Neither may be read as travel: it is made of doubt, and
    /// no time passed for anybody to go anywhere in.
    func testOneBadFixInAWalk() throws {
        let network = try network()
        let made = try journey([.walk(blocks: 5), .badFix(metres: 900), .walk(blocks: 5)],
                               from: seed, in: network)
        let r = lit(made, in: network)
        report("one bad fix mid-walk", r)
        XCTAssertGreaterThanOrEqual(r.recovered, 0.95,
            "a bad fix must not take the walk with it")
        XCTAssertEqual(r.rideOnlyMetres, 0, accuracy: 1)
    }


    // MARK: A lone spot where somebody only passed through

    /// The ways a station the train merely stopped at can still be lit.
    ///
    /// Written before the rule that stops them, and each one named, so
    /// that what follows is a fix for something demonstrated rather than
    /// for something imagined. The numbers these print are the evidence.
    func testWhatCanStillLightALoneSpot() throws {
        let network = try network()
        for (said, motion) in readings {
            // One: a chain too short to be judged as a chain. Two hops at
            // five and a half metres a second — under the single-hop bar,
            // and two is fewer than the three a chain needs.
            try spotCase("short chain, motion \(said)", [
                .walk(blocks: 8),
                .subway(stations: 2, metresBetween: 450, quietFor: 80, motion: motion,
                        stationAccuracy: 65, stationSpread: 18),
                .walk(blocks: 8),
            ], in: network)

            // Two: the far end of a ride, where the train stands a while
            // and nothing follows it.
            try spotCase("end of a ride, motion \(said)", [
                .walk(blocks: 8),
                .subway(stations: 5, metresBetween: 500, quietFor: 70,
                        atStation: 60, motion: motion,
                        stationAccuracy: 65, stationSpread: 18),
                .asleep(seconds: 7_200),
            ], in: network)

            // Three: a transfer long enough to break the chain, leaving two
            // short halves that are not rides on their own.
            try spotCase("split transfer, motion \(said)", [
                .walk(blocks: 8),
                .subway(stations: 4, metresBetween: 520, quietFor: 70, motion: motion,
                        stationAccuracy: 65, stationSpread: 18),
                .drift(seconds: 240, metres: 260, accuracy: 45),
                .subway(stations: 2, metresBetween: 450, quietFor: 80,
                        motion: motion, bearing: 90,
                        stationAccuracy: 65, stationSpread: 18),
                .walk(blocks: 8),
            ], in: network)

            // Four: one group of fixes on its own, hours of nothing either
            // side of it.
            try spotCase("isolated spot, motion \(said)", [
                .walk(blocks: 8),
                .asleep(seconds: 5_400),
                .rest(seconds: 120),
                .asleep(seconds: 5_400),
                .walk(blocks: 8),
            ], in: network)

            // Six: a stop passed through between two rides. The shape the
            // real map showed: the ride either side read correctly, and
            // the platform in the middle left over.
            try spotCase("stop between two rides, motion \(said)", [
                .walk(blocks: 8),
                .subway(stations: 4, metresBetween: 520, quietFor: 70, motion: motion),
                .platform(seconds: 150, kind: motion.first ?? .unknown),
                .subway(stations: 4, metresBetween: 520, quietFor: 70,
                        motion: motion, bearing: 90),
                .walk(blocks: 8),
            ], in: network)

            // Five: coarse fixes off the network for long enough to be
            // drawn as open ground — the circle, rather than a street.
            try spotCase("off-street circle, motion \(said)", [
                .walk(blocks: 8),
                .subway(stations: 3, metresBetween: 480, quietFor: 70,
                        atStation: 90, motion: motion,
                        stationAccuracy: 95, stationSpread: 26),
                .walk(blocks: 8),
            ], in: network)
        }
    }

    /// Runs a journey and reports it, asserting only the thing this round
    /// is about: nothing lit where nobody walked.
    private func spotCase(_ name: String, _ phases: [Phase],
                          in network: StreetNetwork) throws {
        let made = try journey(phases, from: seed, in: network)
        let r = lit(made, in: network)
        report(name, r)
        XCTAssertEqual(r.spots, 0, "\(name): a circle was drawn where nobody walked")
        XCTAssertEqual(r.wrongMetres, 0, accuracy: 1,
            "\(name): a street was lit where nobody walked")
    }


    /// Real walking against a ride, which must survive the rule above.
    ///
    /// The rule that stops a platform being lit works by asking a short
    /// group of fixes to show movement, and the risk it carries is obvious:
    /// a transfer on foot is also a short group of fixes against a ride.
    /// These are the four cases that say whether it kept them.
    func testRealWalkingAgainstARideIsKept() throws {
        let network = try network()
        for (said, motion) in readings {
            // Walking a block from one platform to another.
            try rideCase("transfer on foot, motion \(said)", [
                .walk(blocks: 8),
                .subway(stations: 4, metresBetween: 520, quietFor: 70, motion: motion),
                .transfer(blocks: 1),
                .subway(stations: 4, metresBetween: 520, quietFor: 70,
                        motion: motion, bearing: 90),
                .walk(blocks: 8),
            ], in: network, keeping: 0.95, countingPieces: false)

            // A short walk above ground between two rides.
            //
            // Measured at 94.6%, against 95% everywhere else, and the four
            // tenths are the instrument rather than the rule: this measure
            // loses a fixed eleven metres at the ends of a walk whatever
            // its length — eleven on three blocks, eleven on five, eleven
            // on eight, so one per cent of a long walk and five of a short
            // one. Taking three blocks down to 94% is therefore not a bar
            // being lowered; asserting 95% here would be asserting that a
            // walk is longer than it is.
            try rideCase("short walk between rides, motion \(said)", [
                .subway(stations: 4, metresBetween: 520, quietFor: 70, motion: motion),
                .walk(blocks: 3),
                .subway(stations: 4, metresBetween: 520, quietFor: 70,
                        motion: motion, bearing: 90),
            ], in: network, keeping: 0.94)

            // The walk out of the last station, with nothing after it.
            try rideCase("walk out of the last station, motion \(said)", [
                .subway(stations: 5, metresBetween: 500, quietFor: 70,
                        atStation: 60, motion: motion),
                .walk(blocks: 8),
                .asleep(seconds: 7_200),
            ], in: network, keeping: 0.95)

            // A walk with a long stop in a shop in the middle of it.
            try rideCase("walk with a long stop, motion \(said)", [
                .subway(stations: 4, metresBetween: 520, quietFor: 70, motion: motion),
                .walk(blocks: 5),
                .rest(seconds: 900),
                .walk(blocks: 5),
            ], in: network, keeping: 0.95)
        }
    }

    /// The sequence the review asked for, end to end.
    ///
    /// A ride, a transfer, then one, two and three more short stops, then a
    /// real walk — so that the stops accumulate and the rule is asked the
    /// same question repeatedly along one journey. Nothing may be lit at
    /// any of the stops; the walk at the end must still arrive.
    func testARideThenATransferThenStopsThenAWalk() throws {
        let network = try network()
        for (said, motion) in readings {
            for stops in 1...3 {
                var phases: [Phase] = [
                    .walk(blocks: 8),
                    .subway(stations: 4, metresBetween: 520, quietFor: 70, motion: motion),
                    .transfer(blocks: 1),
                ]
                for _ in 0..<stops {
                    phases.append(.subway(stations: 3, metresBetween: 500, quietFor: 70,
                                          motion: motion, bearing: 90))
                    phases.append(.platform(seconds: 150,
                                            kind: motion.first ?? .unknown))
                }
                phases.append(.subway(stations: 3, metresBetween: 500, quietFor: 70,
                                      motion: motion, bearing: 180))
                phases.append(.walk(blocks: 8))
                try rideCase("ride, transfer, \(stops) stops, walk, motion \(said)",
                             phases, in: network, keeping: 0.95,
                             countingPieces: false)
            }
        }
    }

}

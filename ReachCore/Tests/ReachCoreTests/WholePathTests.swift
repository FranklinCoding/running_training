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
        case subway(stations: Int, metresBetween: Double = 800,
                    quietFor: Double = 45, atStation: Double = 15,
                    motion: [MotionKind] = [.stationary, .unknown])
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

    /// Turns a list of phases into fixes and motion events, walking on from
    /// wherever the previous phase finished.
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
                         let motion):
                let began = time
                var line = [at]
                for stop in 0..<stations {
                    // The hop: nothing recorded at all.
                    time += quiet
                    at = GeoCoordinate(
                        latitude: at.latitude + metresBetween / StreetNetwork.metresPerDegree,
                        longitude: at.longitude)
                    line.append(at)
                    // At the station: a handful of fixes, standing still,
                    // reported with the doubt of a phone that has just come
                    // up out of the ground.
                    var waited = 0.0
                    while waited < atStation {
                        waited += 5
                        time += 5
                        made.samples.append(fix(time, at, 45, 0, spread: 2))
                    }
                    // Core Motion's account of the ride, as it really came:
                    // never a confident vehicle, and whatever it did say
                    // covering the whole of it.
                    let kind = motion[stop % motion.count]
                    made.spells.append(GapWitness.Spell(
                        kind: kind, start: time - quiet - atStation,
                        seconds: quiet + atStation))
                }
                _ = began
                for point in Scenarios.densify(line, everyMetres: 20)
                where made.ridden.last != point { made.ridden.append(point) }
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

        let walkThick = Scenarios.densify(made.walked, everyMetres: 8)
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
        return Result(recovered: total > 0 ? covered / total : 0,
                      missedMetres: total - covered,
                      wrongMetres: wrong, rideOnlyMetres: rideOnly,
                      litMetres: litMetres, pieces: pieces)
    }

    private func report(_ name: String, _ r: Result) {
        print(String(format: "PATH %@: %.1f%% recovered, %.0f m missed, "
                     + "%.0f m wrong (%.0f m ride-only) of %.0f m lit, %d pieces",
                     name, r.recovered * 100, r.missedMetres, r.wrongMetres,
                     r.rideOnlyMetres, r.litMetres, r.pieces))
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
}

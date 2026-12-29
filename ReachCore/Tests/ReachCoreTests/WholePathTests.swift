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
    }

    struct Journey {
        var samples: [LocationSample] = []
        var spells: [GapWitness.Spell] = []
        var steps: [TravelJudge.Steps] = []
        /// The ground actually covered on foot.
        var walked: [GeoCoordinate] = []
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
        guard path.count > 2 else { throw XCTSkip("no run near the seed") }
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
                for point in path where made.walked.last != point { made.walked.append(point) }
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
        var pieces = 0
        for walk in onFoot {
            let legs = matcher.match(walk)
            pieces += legs.count
            explored.add(legs)
        }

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
        for (a, b) in zip(made.walked, made.walked.dropFirst()) {
            let piece = Geo.distance(a, b)
            guard piece > 0 else { continue }
            total += piece
            let middle = GeoCoordinate(latitude: (a.latitude + b.latitude) / 2,
                                       longitude: (a.longitude + b.longitude) / 2)
            if near(middle, drawn) { covered += piece }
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
        midWalk.walked = Array(midWalk.walked[0..<(midWalk.walked.count / 2)])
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
}

import XCTest
@testable import ReachCore

/// Riding must not paint streets, and a walk must not be erased by one bad
/// fix. Every case here is one the field report named.
final class TravelJudgeTests: XCTestCase {
    private let judge = TravelJudge()

    private func spell(_ kind: MotionKind, at start: Double, for seconds: Double)
        -> GapWitness.Spell {
        GapWitness.Spell(kind: kind, start: start, seconds: seconds)
    }

    /// Fixes at one a second from a start time, at a given speed.
    /// A continuous track through several phases, each with its own speed.
    ///
    /// The phases have to join up: building them from separate calls to
    /// `fixes` would send the walker back to the origin between each one,
    /// and the distance covered is the whole point of these tests.
    private func track(_ phases: [(seconds: Double, speed: Double)],
                       from start: Double = 0,
                       at origin: GeoCoordinate = GeoCoordinate(latitude: 40.68,
                                                                longitude: -73.97))
        -> [LocationSample] {
        var samples: [LocationSample] = []
        var metres = 0.0
        var time = start
        for phase in phases {
            var elapsed = 0.0
            while elapsed < phase.seconds {
                samples.append(LocationSample(
                    timestamp: time,
                    latitude: origin.latitude + metres / StreetNetwork.metresPerDegree,
                    longitude: origin.longitude,
                    horizontalAccuracy: 9, speed: phase.speed, course: -1))
                metres += phase.speed
                elapsed += 1
                time += 1
            }
        }
        return samples
    }

    private func fixes(from start: Double, seconds: Double, speed: Double,
                       at origin: GeoCoordinate = GeoCoordinate(latitude: 40.68,
                                                                longitude: -73.97))
        -> [LocationSample] {
        var samples: [LocationSample] = []
        var metres = 0.0
        for second in stride(from: 0.0, through: seconds, by: 1.0) {
            metres += speed
            samples.append(LocationSample(
                timestamp: start + second,
                latitude: origin.latitude + metres / StreetNetwork.metresPerDegree,
                longitude: origin.longitude,
                horizontalAccuracy: 9, speed: speed, course: -1))
        }
        return samples
    }

    /// A ride with lights and traffic is one ride, not several with walks
    /// in between.
    func testTrafficStopsArePartOfTheRide() {
        let spells = [
            spell(.automotive, at: 0, for: 300),
            spell(.stationary, at: 300, for: 120),   // a long light
            spell(.automotive, at: 420, for: 400),
            spell(.stationary, at: 820, for: 60),    // traffic
            spell(.automotive, at: 880, for: 300),
        ]
        let read = judge.readWhatMotionSaid(spells)
        XCTAssertEqual(read.count, 1, "the whole thing is one ride")
        XCTAssertEqual(read.first?.travel, .riding)
        XCTAssertEqual(read.first?.start, 0)
        XCTAssertEqual(read.first?.end, 1180)
    }

    /// A long stop is not traffic. Getting out and spending twenty minutes
    /// somewhere ends the ride.
    func testALongStopIsNotTraffic() {
        let spells = [
            spell(.automotive, at: 0, for: 300),
            spell(.stationary, at: 300, for: 1_200),
            spell(.automotive, at: 1_500, for: 300),
        ]
        let read = judge.readWhatMotionSaid(spells)
        XCTAssertEqual(read.count, 3, "two rides with a stop between them")
        XCTAssertEqual(read[1].travel, .unclear)
    }

    /// The case seen in the field: a minute of "on foot" in the middle of
    /// a car journey. It must not light a street.
    func testAMinuteOfOnFootMidRideDoesNotCount() {
        let spells = [
            spell(.automotive, at: 0, for: 600),
            spell(.walking, at: 600, for: 60),
            spell(.automotive, at: 660, for: 600),
        ]
        // The fixes are what settle it: the car never slowed down, so the
        // minute Core Motion called walking was the phone's mistake. Asked
        // without them the answer is "unclear", which is the honest one —
        // a minute of reported walking is not evidence of a ride either.
        let samples = fixes(from: 0, seconds: 1_260, speed: 11)
        let read = judge.readWhatMotionSaid(spells, samples: samples)
        XCTAssertEqual(read.count, 1, "one ride all the way through")
        XCTAssertEqual(read.first?.travel, .riding)

        XCTAssertTrue(judge.walks(in: samples, spells: spells).isEmpty,
                      "nothing of a car journey is walked")
    }

    /// But a real walk between two rides is a real walk.
    func testARideThenAWalkThenARideKeepsTheWalk() {
        let spells = [
            spell(.automotive, at: 0, for: 600),
            spell(.walking, at: 600, for: 300),
            spell(.automotive, at: 900, for: 600),
        ]
        var samples = fixes(from: 0, seconds: 600, speed: 11)
        samples += fixes(from: 601, seconds: 299, speed: 1.4,
                         at: GeoCoordinate(latitude: 40.70, longitude: -73.97))
        samples += fixes(from: 901, seconds: 599, speed: 11,
                         at: GeoCoordinate(latitude: 40.71, longitude: -73.97))

        let walks = judge.walks(in: samples, spells: spells)
        XCTAssertEqual(walks.count, 1, "the walk in the middle is kept")
        let walk = try? XCTUnwrap(walks.first)
        // Trimmed at both ends, because the moment of getting in or out of
        // a car is not knowable from this.
        XCTAssertGreaterThan(walk?.first?.timestamp ?? 0, 600)
        XCTAssertLessThan(walk?.last?.timestamp ?? .infinity, 900)
    }

    /// Two minutes is a walk worth keeping, which is the case the field
    /// report asked for specifically.
    /// Two minutes on foot between a bus and a train is a real walk on a
    /// real street, and it has to reach the map.
    func testATwoMinuteWalkBetweenTwoRidesSurvives() {
        let spells = [
            spell(.automotive, at: 0, for: 400),
            spell(.walking, at: 400, for: 120),
            spell(.automotive, at: 520, for: 400),
        ]
        // Somebody covering ground at walking pace for those two minutes.
        let samples = track([(400, 11), (120, 1.3), (400, 11)])
        let read = judge.readWhatMotionSaid(spells, samples: samples)
        XCTAssertEqual(read.filter { $0.travel == .onFoot }.count, 1,
                       "the walk between the two rides is kept")
        let walked = judge.walks(in: samples, spells: spells)
        XCTAssertEqual(walked.count, 1, "and it reaches the map as one walk")
    }

    /// The same shape, but nobody moved: a long light in slow traffic.
    func testAFalseWalkAtATrafficLightIsNotAWalk() {
        let spells = [
            spell(.automotive, at: 0, for: 400),
            spell(.walking, at: 400, for: 120),
            spell(.automotive, at: 520, for: 400),
        ]
        let samples = track([(400, 11), (120, 0), (400, 11)])
        let read = judge.readWhatMotionSaid(spells, samples: samples)
        XCTAssertTrue(read.filter { $0.travel == .onFoot }.isEmpty,
                      "standing still in a car is not a walk")
        XCTAssertTrue(judge.walks(in: samples, spells: spells).isEmpty)
    }

    /// And where the fixes cannot say either way, nothing is claimed in
    /// either direction.
    func testAnUnreadableSpellBetweenRidesIsUnclear() {
        let spells = [
            spell(.automotive, at: 0, for: 400),
            spell(.walking, at: 400, for: 120),
            spell(.automotive, at: 520, for: 400),
        ]
        // Three fixes in the window, drifting a few metres: not a walk's
        // worth of ground, not a vehicle's speed.
        // Drifting at 0.2 m/s: 24 m over two minutes, which is neither a
        // walk's worth of ground nor a vehicle's speed.
        let samples = track([(400, 11), (120, 0.2), (400, 11)])
        let read = judge.readWhatMotionSaid(spells, samples: samples)
        XCTAssertEqual(read.filter { $0.travel == .unclear }.count, 1,
                       "it is recorded as unclear, not asserted to be a ride")
        XCTAssertTrue(judge.walks(in: samples, spells: spells).isEmpty,
                      "and unclear shows nothing")
    }

    /// The pedometer settles it where the fixes cannot: steps were taken.
    func testStepsProveAShortWalkBetweenRides() {
        let spells = [
            spell(.automotive, at: 0, for: 400),
            spell(.walking, at: 400, for: 120),
            spell(.automotive, at: 520, for: 400),
        ]
        let samples = track([(400, 11), (120, 0.2), (400, 11)])
        let steps = [TravelJudge.Steps(start: 400, end: 520, steps: 210)]
        let read = judge.readWhatMotionSaid(spells, samples: samples, steps: steps)
        XCTAssertEqual(read.filter { $0.travel == .onFoot }.count, 1,
                       "210 steps in two minutes is somebody walking")
    }

    /// Slow traffic looks exactly like walking by speed alone, so Core
    /// Motion has to be believed over the speedometer.
    func testSlowTrafficIsStillARide() {
        let spells = [spell(.automotive, at: 0, for: 900)]
        // Crawling at 2 m/s — walking pace.
        let samples = fixes(from: 0, seconds: 900, speed: 2)
        XCTAssertTrue(judge.walks(in: samples, spells: spells).isEmpty,
                      "a bus in traffic is not a walk")
    }

    /// A bus is automotive to Core Motion, and so is a train.
    func testABusRideCountsForNothing() {
        let spells = [spell(.automotive, at: 0, for: 1_200)]
        let samples = fixes(from: 0, seconds: 1_200, speed: 9)
        XCTAssertTrue(judge.walks(in: samples, spells: spells).isEmpty)
    }

    /// Cycling is riding. It covers ground nobody walked.
    func testCyclingIsRiding() {
        let spells = [spell(.cycling, at: 0, for: 900)]
        let samples = fixes(from: 0, seconds: 900, speed: 5.5)
        XCTAssertTrue(judge.walks(in: samples, spells: spells).isEmpty)
    }

    /// Running counts. It is still somebody's feet on a street.
    func testRunningCounts() {
        let spells = [spell(.running, at: 0, for: 900)]
        let samples = fixes(from: 0, seconds: 900, speed: 3.2)
        let walks = judge.walks(in: samples, spells: spells)
        XCTAssertEqual(walks.count, 1, "a run is a walk for this purpose")
        XCTAssertGreaterThan(walks.first?.count ?? 0, 700)
    }

    /// One absurd speed is a bad fix. It must not erase the walk around it.
    func testOneSpeedSpikeDoesNotEraseAWalk() {
        let spells = [spell(.walking, at: 0, for: 900)]
        var samples = fixes(from: 0, seconds: 900, speed: 1.4)
        // One fix claiming 25 m/s, as a reflection off a building does.
        samples[450] = LocationSample(timestamp: samples[450].timestamp,
                                      latitude: samples[450].latitude,
                                      longitude: samples[450].longitude,
                                      horizontalAccuracy: 9, speed: 25, course: -1)
        let walks = judge.walks(in: samples, spells: spells)
        XCTAssertEqual(walks.count, 1, "still one walk")
        XCTAssertGreaterThan(walks.first?.count ?? 0, 700, "and almost all of it kept")
    }

    /// Old data, recorded before the activity history was kept: speed is
    /// all there is, and it has to hold for a minute to mean anything.
    func testWithoutMotionHistorySustainedSpeedDecides() {
        let riding = fixes(from: 0, seconds: 600, speed: 12)
        XCTAssertTrue(judge.walks(in: riding, spells: []).isEmpty,
                      "ten minutes at 12 m/s is a vehicle, whatever Core Motion says")

        let walking = fixes(from: 0, seconds: 600, speed: 1.4)
        let walks = judge.walks(in: walking, spells: [])
        XCTAssertEqual(walks.count, 1, "and walking pace with no history is a walk")
    }

    /// A short burst of speed in old data is not a ride.
    func testABriefBurstOfSpeedIsNotARide() {
        var samples = fixes(from: 0, seconds: 300, speed: 1.4)
        samples += fixes(from: 301, seconds: 20, speed: 14,
                         at: GeoCoordinate(latitude: 40.70, longitude: -73.97))
        samples += fixes(from: 322, seconds: 300, speed: 1.4,
                         at: GeoCoordinate(latitude: 40.701, longitude: -73.97))
        let rides = judge.readSustainedSpeed(samples)
        XCTAssertTrue(rides.isEmpty, "twenty seconds is not sustained")
    }

    /// What is not known shows nothing. This is the rule that keeps a
    /// guess off the map.
    func testAnUnclearStretchContributesNothing() {
        let spells = [spell(.unknown, at: 0, for: 900)]
        let samples = fixes(from: 0, seconds: 900, speed: 1.4)
        let stretches = judge.judge(samples, spells: spells)
        XCTAssertTrue(stretches.allSatisfy { $0.travel != .onFoot },
                      "nothing is claimed as walking")
        XCTAssertTrue(judge.walks(in: samples, spells: spells).isEmpty)
    }

    /// The split between a ride and the walk after it lands in the right
    /// place, give or take the blur.
    func testTheSplitBetweenRidingAndWalkingIsInTheRightPlace() {
        let spells = [
            spell(.automotive, at: 0, for: 600),
            spell(.walking, at: 600, for: 600),
        ]
        let stretches = judge.judge(fixes(from: 0, seconds: 1_200, speed: 3),
                                    spells: spells)
        let ride = stretches.first { $0.travel == .riding }
        let walk = stretches.first { $0.travel == .onFoot }
        XCTAssertEqual(ride?.end ?? 0, 600, accuracy: 2)
        XCTAssertEqual(walk?.start ?? 0, 600, accuracy: 2)
    }

    // MARK: Reading a chain of hops

    /// Fixes at one station: a handful in about one place, coarse.
    private func station(at place: GeoCoordinate, from: Double,
                         seconds: Double = 15) -> [LocationSample] {
        var out: [LocationSample] = []
        var waited = 0.0
        while waited < seconds {
            waited += 5
            out.append(LocationSample(timestamp: from + waited,
                                      latitude: place.latitude,
                                      longitude: place.longitude,
                                      horizontalAccuracy: 45, speed: 0, course: -1))
        }
        return out
    }

    /// A line of stations `metres` apart on the given bearings, with
    /// `silence` seconds of nothing between each.
    private func line(from start: GeoCoordinate, bearings: [Double],
                      metres: Double, silence: Double) -> [LocationSample] {
        var samples = station(at: start, from: 1_000)
        var at = start
        var time = samples.last?.timestamp ?? 1_000
        for bearing in bearings {
            time += silence
            at = GeoCoordinate(
                latitude: at.latitude
                    + metres * cos(bearing * .pi / 180) / StreetNetwork.metresPerDegree,
                longitude: at.longitude
                    + metres * sin(bearing * .pi / 180)
                    / (StreetNetwork.metresPerDegree * cos(at.latitude * .pi / 180)))
            let group = station(at: at, from: time)
            samples += group
            time = group.last?.timestamp ?? time
        }
        return samples
    }

    private let somewhere = GeoCoordinate(latitude: 40.6815, longitude: -73.9771)

    /// Six stations four hundred metres apart, ninety seconds between.
    ///
    /// Four hundred metres in ninety seconds is four and a half metres a
    /// second: too slow for the single-hop rule, which wants six, and far
    /// too fast to be walked six times over. No one hop here is evidence of
    /// anything; the chain of them is.
    func testAChainOfSlowHopsIsARide() {
        let samples = line(from: somewhere, bearings: Array(repeating: 0, count: 6),
                           metres: 400, silence: 90)
        let rides = judge.readImpossibleJumps(samples)
        XCTAssertEqual(rides.count, 1, "one ride, not six and not none")
        XCTAssertEqual(rides.first?.start ?? 0, 1_015, accuracy: 20)
        XCTAssertEqual(rides.first?.end ?? 0, samples.last?.timestamp ?? 0, accuracy: 20)
    }

    /// Stations two hundred and seventy metres apart, two minutes apart.
    ///
    /// Two and a quarter metres a second, which is inside a brisk walk. The
    /// chain is not called a ride on pace alone and must not be — this is
    /// the limit of what the evidence carries, and it is recorded here so
    /// that it is a decision rather than an accident.
    func testAChainTooSlowToJudgeIsNotARide() {
        let samples = line(from: somewhere, bearings: Array(repeating: 0, count: 6),
                           metres: 270, silence: 120)
        XCTAssertTrue(judge.readImpossibleJumps(samples).isEmpty,
                      "walking pace is walking pace, however often the signal goes")
    }

    /// Going back and forth over one neighbourhood, losing the signal.
    ///
    /// Every number a ride is judged on is met except the last: the pace is
    /// there, the silence is there, there are six hops of it. What is not
    /// there is anywhere to have gone. Half an hour of this is somebody in
    /// and out of buildings, not a train.
    func testAChainThatGoesNowhereIsNotARide() {
        let samples = line(from: somewhere, bearings: [0, 180, 0, 180, 0, 180],
                           metres: 400, silence: 90)
        XCTAssertTrue(judge.readImpossibleJumps(samples).isEmpty,
                      "a chain of hops that ends where it started is not a ride")
    }

    /// And the same chain, with the pedometer saying somebody was walking.
    func testStepsOverrideAChainOfHops() {
        let samples = line(from: somewhere, bearings: Array(repeating: 0, count: 6),
                           metres: 400, silence: 90)
        XCTAssertEqual(judge.readImpossibleJumps(samples).count, 1)
        let walked = [TravelJudge.Steps(start: 1_000,
                                        end: samples.last?.timestamp ?? 0,
                                        steps: 1_400)]
        XCTAssertTrue(judge.readImpossibleJumps(samples, steps: walked).isEmpty,
                      "a passenger takes no steps, and this one took plenty")
    }

    /// One conclusive hop carries the short ones either side of it.
    func testOneLongHopCarriesTheChain() {
        // Short, slow hops that could not stand on their own.
        let samples = line(from: somewhere, bearings: [0, 0, 0],
                           metres: 300, silence: 110)
        let slow = judge.readImpossibleJumps(samples)
        XCTAssertTrue(slow.isEmpty, "three slow hops are not enough on their own")
        // The same, with a mile under the river in the middle of it.
        let withRiver = line(from: somewhere, bearings: [0, 0, 0, 0],
                             metres: 300, silence: 110)
        let cut = withRiver.count / 2
        let spliced = Array(withRiver[..<cut]) + withRiver[cut...].map {
            LocationSample(timestamp: $0.timestamp + 150,
                           latitude: $0.latitude + 1_600 / StreetNetwork.metresPerDegree,
                           longitude: $0.longitude,
                           horizontalAccuracy: $0.horizontalAccuracy,
                           speed: $0.speed, course: $0.course)
        }
        let rides = judge.readImpossibleJumps(spliced)
        XCTAssertEqual(rides.count, 1, "one ride over the whole of it")
        XCTAssertEqual(rides.first?.start ?? 0, 1_015, accuracy: 20,
                       "including the slow hops before the long one")
        XCTAssertEqual(rides.first?.end ?? 0, spliced.last?.timestamp ?? 0, accuracy: 20,
                       "and the ones after it")
    }

}

/// Item 10, as a property of the rebuild: a street only ever driven goes
/// dark, and a street also walked stays lit.
final class RidingAndWalkingTogetherTests: XCTestCase {
    private func network() throws -> StreetNetwork { try BundledNetwork.required() }

    private func fixes(along points: [GeoCoordinate], from: Double,
                       speed: Double) -> [LocationSample] {
        var samples: [LocationSample] = []
        var time = from
        for (index, point) in points.enumerated() {
            if index > 0 { time += Geo.distance(points[index - 1], point) / speed }
            samples.append(LocationSample(timestamp: time,
                                          latitude: point.latitude,
                                          longitude: point.longitude,
                                          horizontalAccuracy: 9, speed: speed, course: -1))
        }
        return samples
    }

    /// A drive up an avenue and a walk along a side street. Only the side
    /// street may end up lit.
    func testOnlyTheWalkedStreetIsLit() throws {
        let network = try network()
        let seed = GeoCoordinate(latitude: 40.6815, longitude: -73.9771)
        // Two separate pieces of road near the seed.
        let edges = network.edges(near: seed, radius: 200).sorted()
        let driven = try XCTUnwrap(edges.first)
        let walked = try XCTUnwrap(edges.last)
        guard driven != walked else { throw XCTSkip("need two streets") }

        let drivenPoints = Scenarios.densify(network.points(of: driven), everyMetres: 8)
        let walkedPoints = Scenarios.densify(network.points(of: walked), everyMetres: 8)
        guard drivenPoints.count > 3, walkedPoints.count > 3 else {
            throw XCTSkip("streets too short to walk")
        }

        var samples = fixes(along: drivenPoints, from: 1_000, speed: 11)
        let drivingEnded = samples.last?.timestamp ?? 1_000
        samples += fixes(along: walkedPoints, from: drivingEnded + 400, speed: 1.35)

        let spells = [
            GapWitness.Spell(kind: .automotive, start: 1_000,
                             seconds: drivingEnded - 1_000 + 1),
            GapWitness.Spell(kind: .walking, start: drivingEnded + 390,
                             seconds: (samples.last?.timestamp ?? 0) - drivingEnded - 380),
        ]

        let judge = TravelJudge()
        let walks = judge.walks(in: samples, spells: spells)
        XCTAssertEqual(walks.count, 1, "one walk, after the drive")

        // Everything kept is from the walking half.
        let kept = walks.flatMap { $0 }
        XCTAssertTrue(kept.allSatisfy { $0.timestamp > drivingEnded },
                      "nothing from the drive survives into the map")

        // And matching only what was kept lights the walked street, not
        // the driven one.
        let matcher = MapMatcher(network: network)
        var explored = ExploredNetwork(network: network)
        explored.add(matcher.match(kept))
        let lit = Set(explored.walkedStretches().map { network.street(of: $0.edge) })
        XCTAssertFalse(lit.isEmpty, "the walk lit something")
        XCTAssertFalse(lit.contains(network.street(of: driven)),
                       "the driven street is dark")
    }

    /// A street driven on the way out and walked on the way back stays
    /// lit, because the walking half is still in the record.
    func testAStreetBothDrivenAndWalkedStaysLit() throws {
        let network = try network()
        let seed = GeoCoordinate(latitude: 40.6815, longitude: -73.9771)
        let edge = try XCTUnwrap(network.edges(near: seed, radius: 200).sorted().first)
        let points = Scenarios.densify(network.points(of: edge), everyMetres: 8)
        guard points.count > 3 else { throw XCTSkip("street too short") }

        var samples = fixes(along: points, from: 1_000, speed: 11)
        let drivingEnded = samples.last?.timestamp ?? 1_000
        // Back down the same street on foot, twenty minutes later.
        samples += fixes(along: points.reversed(), from: drivingEnded + 1_200, speed: 1.35)

        let spells = [
            GapWitness.Spell(kind: .automotive, start: 1_000,
                             seconds: drivingEnded - 1_000 + 1),
            GapWitness.Spell(kind: .walking, start: drivingEnded + 1_190,
                             seconds: (samples.last?.timestamp ?? 0) - drivingEnded - 1_180),
        ]

        let kept = TravelJudge().walks(in: samples, spells: spells).flatMap { $0 }
        let matcher = MapMatcher(network: network)
        var explored = ExploredNetwork(network: network)
        explored.add(matcher.match(kept))
        let lit = Set(explored.walkedStretches().map { network.street(of: $0.edge) })
        XCTAssertTrue(lit.contains(network.street(of: edge)),
                      "walked once is enough, whatever else happened on it")
    }
    // MARK: One stop, several records

    /// Core Motion reports a stop as several changes, and changes its mind
    /// about what standing still is called while it does: stationary, then
    /// unknown, then stationary again. Each of those is a separate record,
    /// and none of them has walking on both sides of it — so the fold that
    /// keeps a stop inside its walk could not see a stop at all.
    func testAStopSplitAcrossThreeRecordsIsStillOneStop() {
        let judge = TravelJudge()
        let whole = judge.readWhatMotionSaid([
            GapWitness.Spell(kind: .walking, start: 0, seconds: 120),
            GapWitness.Spell(kind: .stationary, start: 120, seconds: 60),
            GapWitness.Spell(kind: .walking, start: 180, seconds: 120),
        ])
        let split = judge.readWhatMotionSaid([
            GapWitness.Spell(kind: .walking, start: 0, seconds: 120),
            GapWitness.Spell(kind: .stationary, start: 120, seconds: 20),
            GapWitness.Spell(kind: .unknown, start: 140, seconds: 20),
            GapWitness.Spell(kind: .stationary, start: 160, seconds: 20),
            GapWitness.Spell(kind: .walking, start: 180, seconds: 120),
        ])
        XCTAssertEqual(split.count, 1, "the whole thing is one walk")
        XCTAssertEqual(split, whole, "and the same walk as when it arrived in one record")
        XCTAssertEqual(split.first?.travel, .onFoot)
        XCTAssertEqual(split.first?.seconds, 300)
    }

    /// The limit applies to the whole wait, not to each record of it.
    ///
    /// Three records of eleven minutes each are a wait of over half an hour,
    /// and half an hour is not a pause in a walk however it is reported.
    func testTheLimitAppliesToTheWholeWaitNotEachRecord() {
        let judge = TravelJudge()
        let eleven = 660.0
        let split = judge.readWhatMotionSaid([
            GapWitness.Spell(kind: .walking, start: 0, seconds: 120),
            GapWitness.Spell(kind: .stationary, start: 120, seconds: eleven),
            GapWitness.Spell(kind: .unknown, start: 120 + eleven, seconds: eleven),
            GapWitness.Spell(kind: .stationary, start: 120 + 2 * eleven, seconds: eleven),
            GapWitness.Spell(kind: .walking, start: 120 + 3 * eleven, seconds: 120),
        ])
        XCTAssertEqual(split.count, 3, "the long wait breaks the walk in two")
        XCTAssertEqual(split.map(\.travel), [.onFoot, .unclear, .onFoot])
        XCTAssertEqual(split[1].seconds, 3 * eleven,
                       "and the wait is recorded as the whole of itself")
    }

    /// The same for a stop in traffic, reported in pieces.
    func testATrafficStopSplitAcrossRecordsStillFoldsIntoTheRide() {
        let judge = TravelJudge()
        let folded = judge.readWhatMotionSaid([
            GapWitness.Spell(kind: .automotive, start: 0, seconds: 300),
            GapWitness.Spell(kind: .stationary, start: 300, seconds: 40),
            GapWitness.Spell(kind: .unknown, start: 340, seconds: 40),
            GapWitness.Spell(kind: .automotive, start: 380, seconds: 300),
        ])
        XCTAssertEqual(folded.count, 1, "one drive with a red light in it")
        XCTAssertEqual(folded.first?.travel, .riding)
    }

}

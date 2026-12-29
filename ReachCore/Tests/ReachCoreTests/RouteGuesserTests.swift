import XCTest
@testable import ReachCore

/// Cuts sections out of a known walk and asks for them back.
///
/// The standard throughout is the one that matters for a map somebody
/// believes: **a gap is better than a wrong street.** A test that refuses
/// to guess is a pass. A test that guesses wrong is a failure however
/// plausible the guess looked.
final class RouteGuesserTests: XCTestCase {
    private func network() throws -> StreetNetwork { try BundledNetwork.required() }

    /// A walk, with the middle removed and a witness built from what the
    /// removed part actually was — which is what Core Motion would have
    /// remembered.
    private struct Cut {
        var gap: Gap
        var witness: GapWitness
        var truth: [LocationSample]
    }

    /// Cuts `minutes` out of the middle of a scenario and builds the
    /// witness Core Motion would have left behind.
    ///
    /// The pedometer's distance comes from the scenario's **clean** route,
    /// not from the recorded fixes, because that is what a pedometer
    /// measures: steps on the ground, with no GPS in it at all. Summing
    /// the drifted fixes instead would hand the guesser a distance
    /// inflated by every wobble, which is not the problem it will face.
    /// A few per cent of error is added, which is.
    private func cut(_ scenario: Scenarios.Case, minutes: Double,
                     stepsPerMetre: Double = 1.38,
                     pedometerError: Double = 1.03,
                     activity: MotionKind = .walking) -> Cut? {
        let samples = atWalkingPace(scenario)
        guard samples.count > 12, scenario.truth.count == samples.count else { return nil }
        let seconds = minutes * 60
        let midpoint = (samples.first!.timestamp + samples.last!.timestamp) / 2
        let from = midpoint - seconds / 2, to = midpoint + seconds / 2
        guard let a = samples.lastIndex(where: { $0.timestamp <= from }),
              let b = samples.firstIndex(where: { $0.timestamp >= to }), b > a + 2 else { return nil }

        var metres = 0.0
        for i in a..<b { metres += Geo.distance(scenario.truth[i], scenario.truth[i + 1]) }
        guard metres > 40 else { return nil }

        let gap = Gap(before: samples[a], after: samples[b])
        let measured = metres * pedometerError
        let witness = GapWitness(
            start: gap.start, end: gap.end,
            steps: Int(measured * stepsPerMetre), metres: measured,
            spells: [.init(kind: activity, start: gap.start, seconds: gap.seconds)])
        return Cut(gap: gap, witness: witness, truth: Array(samples[(a + 1)..<b]))
    }

    /// The scenarios are spaced for the matcher, not for a clock: their
    /// fixes work out at between 2.5 and 3.3 metres per second, which is
    /// faster than anybody walks. Timing matters here in a way it does not
    /// there — how long a gap lasted is a third of the evidence — so the
    /// same positions are re-stamped at an ordinary walking pace.
    private func atWalkingPace(_ scenario: Scenarios.Case,
                               metresPerSecond: Double = 1.35) -> [LocationSample] {
        var time = 1_700_000_000.0
        var result: [LocationSample] = []
        for (index, point) in scenario.recorded.enumerated() {
            if index > 0 {
                time += Geo.distance(scenario.truth[index - 1], scenario.truth[index]) / metresPerSecond
            }
            result.append(LocationSample(timestamp: time,
                                         latitude: point.latitude, longitude: point.longitude,
                                         horizontalAccuracy: max(5, scenario.metresOfDrift),
                                         speed: metresPerSecond, course: -1))
        }
        return result
    }

    /// How much of a guessed route really was walked, measured on the
    /// ground rather than by name.
    ///
    /// Comparing street identities was the first attempt and it is unfair
    /// to parks: a path with no name is its own street for every segment,
    /// so two routes along the very same gravel can share no identity at
    /// all and score zero. What matters to somebody looking at the map is
    /// whether the line is drawn where they walked, so that is what is
    /// measured — the share of the guessed route that lies within a
    /// street's width of the real one.
    private func correctness(_ route: [Int32], truth: [LocationSample],
                             network: StreetNetwork) -> Double {
        guard !route.isEmpty, truth.count > 1 else { return 0 }
        let walked = truth.map(\.coordinate)
        var right = 0.0, total = 0.0
        for edge in route {
            let points = network.points(of: edge)
            guard points.count > 1 else { continue }
            for (a, b) in zip(points, points.dropFirst()) {
                let piece = Geo.distance(a, b)
                guard piece > 0 else { continue }
                total += piece
                let middle = GeoCoordinate(latitude: (a.latitude + b.latitude) / 2,
                                           longitude: (a.longitude + b.longitude) / 2)
                let nearest = walked.map { Geo.distance($0, middle) }.min() ?? .infinity
                if nearest <= 25 { right += piece }
            }
        }
        return total > 0 ? right / total : 0
    }

    private func walk(_ name: String, seed: UInt64) throws -> Scenarios.Case {
        let network = try network()
        guard let scenario = Scenarios.all(network: network, seed: seed)
            .first(where: { $0.name == name }) else {
            throw XCTSkip("no \(name) scenario on the bundled network")
        }
        return scenario
    }

    /// The headline, over every scenario, five cut lengths and six seeds.
    /// Twelve cuts was not enough to say anything about a 95% target.
    func testCutsOfEveryLength() throws {
        let network = try network()
        let guesser = RouteGuesser(network: network)
        var filled = 0, correctEnough = 0, refused = 0, unsure = 0
        var scores: [Double] = []
        var reasons: [String: Int] = [:]
        var worst: (name: String, minutes: Double, right: Double)?

        let names = ["Round the block", "A park path", "Over the bridge",
                     "Two close parallel streets", "Midtown drift"]
        for seed in [0xC0FFEE, 0xB0DE01, 0xB0DE02, 0xB0DE03, 0xB0DE04, 0xB0DE05] {
            for name in names {
                guard let scenario = try? walk(name, seed: UInt64(seed)) else { continue }
                for minutes in [1.0, 2.0, 3.0, 5.0, 8.0, 10.0] {
                    guard let piece = cut(scenario, minutes: minutes) else { continue }
                    let guess = guesser.guess(piece.gap, witness: piece.witness)
                    // Group the reasons, with the numbers taken out, so
                    // the shape of the refusals is visible.
                    let grouped = guess.reason.replacingOccurrences(
                        of: "[0-9]+", with: "N", options: .regularExpression)
                    reasons[grouped, default: 0] += 1
                    switch guess.verdict {
                    case .left:
                        refused += 1
                    case .unsure:
                        unsure += 1
                    case .filled:
                        filled += 1
                        let right = correctness(guess.routes[0], truth: piece.truth,
                                                network: network)
                        scores.append(right)
                        if right >= 0.8 { correctEnough += 1 }
                        if worst == nil || right < worst!.right {
                            worst = (name, minutes, right)
                        }
                        if right < 0.8 {
                            let (_, lengths, _) = guesser.candidates(for: piece.gap,
                                                                  paced: piece.witness.metres ?? 0)
                            print(String(format: "GUESS BAD %@ %.0f min seed %x: %.0f%% right, "
                                         + "paced %.0f, routes %@, %@",
                                         name, minutes, seed, right * 100,
                                         piece.witness.metres ?? 0,
                                         lengths.map { String(format: "%.0f", $0) }
                                            .joined(separator: "/"), guess.reason))
                        }
                    }
                }
            }
        }
        for (reason, count) in reasons.sorted(by: { $0.value > $1.value }) {
            print("GUESS why: \(count) × \(reason)")
        }
        let cuts = filled + unsure + refused
        print("GUESS \(cuts) cuts: \(filled) filled, \(unsure) unsure, \(refused) left alone")
        XCTAssertGreaterThan(cuts, 100, "the sample has to be big enough to mean something")

        guard filled > 0 else {
            print("GUESS nothing was filled in at all")
            return
        }
        let share = Double(correctEnough) / Double(filled)
        let average = scores.reduce(0, +) / Double(scores.count)
        print(String(format: "GUESS accuracy: %d/%d filled routes mostly right (%.1f%%), "
                     + "%.1f%% average", correctEnough, filled, share * 100, average * 100))
        if let worst {
            print(String(format: "GUESS worst fill: %@ at %.0f min, %.0f%% right",
                         worst.name, worst.minutes, worst.right * 100))
        }
        // The gate for drawing these on the map.
        print(String(format: "GUESS gate: drawing is %@",
                     share >= 0.95 ? "ALLOWED" : "REFUSED"))
        XCTAssertGreaterThanOrEqual(average, 0.8,
                                    "routes it chose to fill should mostly be right")
    }

    /// A bus ride through the gap must never be painted, however neatly a
    /// street fits the distance.
    func testAVehicleIsNeverGuessed() throws {
        let network = try network()
        let guesser = RouteGuesser(network: network)
        let scenario = try walk("Midtown drift", seed: 0xB0A7)
        let piece = try XCTUnwrap(cut(scenario, minutes: 5, activity: .automotive))
        XCTAssertEqual(guesser.guess(piece.gap, witness: piece.witness).verdict, .left)

        // Even a short stretch of vehicle in an otherwise walking gap.
        var mixed = try XCTUnwrap(cut(scenario, minutes: 5))
        mixed.witness.spells.append(.init(kind: .automotive, start: mixed.gap.start + 60,
                                          seconds: 90))
        XCTAssertEqual(guesser.guess(mixed.gap, witness: mixed.witness).verdict, .left,
                       "part of a bus is still a bus")
    }

    /// Too few steps for the ground covered means something carried you.
    func testTooFewStepsIsLeftAlone() throws {
        let network = try network()
        let guesser = RouteGuesser(network: network)
        let scenario = try walk("Midtown drift", seed: 0xB0A8)
        var piece = try XCTUnwrap(cut(scenario, minutes: 5))
        piece.witness.steps = 30
        XCTAssertEqual(guesser.guess(piece.gap, witness: piece.witness).verdict, .left)

        piece.witness.steps = nil
        XCTAssertEqual(guesser.guess(piece.gap, witness: piece.witness).verdict, .left,
                       "no pedometer, no guess")
    }

    /// With no motion history at all — the gap predates this feature —
    /// nothing is invented.
    func testNoWitnessMeansNoGuess() throws {
        let network = try network()
        let guesser = RouteGuesser(network: network)
        let scenario = try walk("Round the block", seed: 0xB0A9)
        let piece = try XCTUnwrap(cut(scenario, minutes: 3))
        let empty = GapWitness(start: piece.gap.start, end: piece.gap.end, asked: false)
        XCTAssertEqual(guesser.guess(piece.gap, witness: empty).verdict, .left)
    }

    /// Two avenues a block apart, both fitting the steps and the time, is
    /// the case that must come back unsure rather than pick one.
    func testParallelStreetsAreNotGuessedAt() throws {
        let network = try network()
        let guesser = RouteGuesser(network: network)
        let scenario = try walk("Two close parallel streets", seed: 0xB0AA)
        guard let piece = cut(scenario, minutes: 3) else { throw XCTSkip("no usable cut") }
        let guess = guesser.guess(piece.gap, witness: piece.witness)
        if guess.verdict == .filled {
            let right = correctness(guess.routes[0], truth: piece.truth, network: network)
            XCTAssertGreaterThanOrEqual(right, 0.8,
                                        "if it picks between parallel streets it must be right")
        }
    }
}

final class GapFinderTests: XCTestCase {
    private func sample(_ t: Double, _ at: GeoCoordinate) -> LocationSample {
        LocationSample(timestamp: t, latitude: at.latitude, longitude: at.longitude,
                       horizontalAccuracy: 5, speed: 1.4, course: 90)
    }

    func testFindsTheSilences() {
        let samples = [
            sample(0, barclays),
            sample(10, offset(barclays, east: 14)),
            // A four minute hole.
            sample(250, offset(barclays, east: 300)),
            sample(260, offset(barclays, east: 314)),
        ]
        let gaps = GapFinder.gaps(in: samples)
        XCTAssertEqual(gaps.count, 1)
        XCTAssertEqual(gaps[0].seconds, 240, accuracy: 0.1)
        XCTAssertEqual(gaps[0].id, "10-250")
    }

    func testIgnoresTheOrdinaryAndTheAbsurd() {
        var limits = GapFinder.Limits()
        limits.shortest = 60
        limits.longest = 600
        limits.furthest = 1000

        // Too short to have lost anything.
        XCTAssertTrue(GapFinder.gaps(in: [sample(0, barclays), sample(30, barclays)],
                                     limits: limits).isEmpty)
        // Too long to guess about.
        XCTAssertTrue(GapFinder.gaps(in: [sample(0, barclays), sample(900, barclays)],
                                     limits: limits).isEmpty)
        // Too far apart for any walk.
        XCTAssertTrue(GapFinder.gaps(in: [sample(0, barclays),
                                          sample(300, offset(barclays, east: 4000))],
                                     limits: limits).isEmpty)
    }

    func testTheIdSurvivesAReread() {
        let gap = Gap(before: sample(1_700_000_010.4, barclays),
                      after: sample(1_700_000_250.6, barclays))
        XCTAssertEqual(gap.id, Gap(before: sample(1_700_000_010.4, barclays),
                                   after: sample(1_700_000_250.6, barclays)).id)
    }
}

final class GapWitnessTests: XCTestCase {
    func testItKnowsWhatTheGapMostlyWas() {
        let witness = GapWitness(start: 0, end: 300, steps: 400, metres: 290, spells: [
            .init(kind: .walking, start: 0, seconds: 200),
            .init(kind: .stationary, start: 200, seconds: 100),
        ])
        XCTAssertEqual(witness.mainly, .walking)
        XCTAssertEqual(witness.seconds(of: .walking), 200)
        XCTAssertFalse(witness.touchedAVehicle)
        XCTAssertEqual(try XCTUnwrap(witness.stride), 0.725, accuracy: 0.01)
    }

    func testEvenAShortRideCounts() {
        let witness = GapWitness(start: 0, end: 600, steps: 300, metres: 220, spells: [
            .init(kind: .walking, start: 0, seconds: 540),
            .init(kind: .automotive, start: 540, seconds: 60),
        ])
        XCTAssertEqual(witness.mainly, .walking)
        XCTAssertTrue(witness.touchedAVehicle, "a minute of bus is still a bus")
    }

    func testItSurvivesBeingStored() throws {
        let witness = GapWitness(start: 1_700_000_000, end: 1_700_000_300, steps: 400,
                                 metres: 290, floorsUp: 1, floorsDown: 0,
                                 spells: [.init(kind: .walking, start: 0, seconds: 300)])
        let back = try JSONDecoder().decode(GapWitness.self,
                                            from: JSONEncoder().encode(witness))
        XCTAssertEqual(back, witness)
    }
}

/// A long straight avenue, which is the shape of gap this should be good
/// at: there is one sensible way to walk it, so it ought to be filled in
/// rather than refused.
///
/// It is also the case that caught the sidewalk bug. An avenue is a
/// roadway and two pavements, and compared edge by edge those are three
/// different routes up the same street — so the guesser found rivals
/// where there were none and refused a gap it should have filled.
final class StraightAvenueTests: XCTestCase {
    private func network() throws -> StreetNetwork { try BundledNetwork.required() }

    /// Follows one street as far as it goes, collecting its edges.
    private func avenue(in network: StreetNetwork, from seed: GeoCoordinate,
                        blocks: Int) -> [Int32]? {
        // Roadways only. Following any edge of the street walks up the
        // road for one block and back down the pavement for the next,
        // which is a zigzag half as long again as the street — and then
        // nothing matches its length, for a reason that has nothing to do
        // with the guesser.
        func isRoadway(_ edge: Int32) -> Bool {
            let e = network.edges[Int(edge)]
            return e.parent < 0 || e.parent == edge
        }
        for candidate in network.edges(near: seed, radius: 120).sorted()
            where isRoadway(candidate) {
            guard network.name(of: candidate) != nil else { continue }
            let street = network.street(of: candidate)
            var run = [candidate]
            var node = network.edges[Int(candidate)].to
            var guard_ = 0
            while run.count < blocks, guard_ < 200 {
                guard_ += 1
                let next = network.outgoing(node).sorted().first {
                    isRoadway($0) && network.street(of: $0) == street && !run.contains($0)
                }
                guard let next else { break }
                run.append(next)
                let e = network.edges[Int(next)]
                node = e.from == node ? e.to : e.from
            }
            if run.count >= blocks { return run }
        }
        return nil
    }

    private func walkAlong(_ edges: [Int32], in network: StreetNetwork,
                           drift: Double, seed: UInt64) -> (truth: [GeoCoordinate],
                                                            samples: [LocationSample])? {
        var path: [GeoCoordinate] = []
        for edge in edges {
            for point in network.points(of: edge) where path.last != point { path.append(point) }
        }
        guard path.count > 4 else { return nil }
        let dense = Scenarios.densify(path, everyMetres: 8)
        var random = SplitMix64(seed: seed)
        var time = 1_700_000_000.0
        var samples: [LocationSample] = []
        for (index, point) in dense.enumerated() {
            if index > 0 { time += Geo.distance(dense[index - 1], point) / 1.35 }
            let wobble = drift / StreetNetwork.metresPerDegree
            samples.append(LocationSample(
                timestamp: time,
                latitude: point.latitude + random.nextDouble(in: -0.5...0.5) * wobble,
                longitude: point.longitude + random.nextDouble(in: -0.5...0.5) * wobble,
                horizontalAccuracy: max(5, drift), speed: 1.35, course: -1))
        }
        return (dense, samples)
    }

    /// Gaps of three to eight blocks up a straight avenue.
    func testGapsOfThreeToEightBlocks() throws {
        let network = try network()
        let guesser = RouteGuesser(network: network)
        // Public landmarks only; nothing personal.
        let seeds: [(String, GeoCoordinate)] = [
            ("Brooklyn", GeoCoordinate(latitude: 40.6815, longitude: -73.9771)),
            ("Midtown", GeoCoordinate(latitude: 40.7549, longitude: -73.9840)),
            ("Upper West", GeoCoordinate(latitude: 40.7870, longitude: -73.9754)),
        ]
        var filled = 0, right = 0, unsure = 0, refused = 0
        var scores: [Double] = []

        for (place, seed) in seeds {
            for blocks in 3...8 {
                guard let edges = avenue(in: network, from: seed, blocks: blocks + 4),
                      let walk = walkAlong(edges, in: network, drift: 8,
                                           seed: UInt64(blocks) &* 7717) else { continue }
                let samples = walk.samples
                guard samples.count > 20 else { continue }
                // Cut the middle out, keeping a little at each end.
                let a = samples.count / 6
                let b = samples.count - samples.count / 6
                guard b > a + 4 else { continue }
                var metres = 0.0
                for i in a..<b { metres += Geo.distance(walk.truth[i], walk.truth[i + 1]) }
                guard metres > 150 else { continue }

                let gap = Gap(before: samples[a], after: samples[b])
                let measured = metres * 1.03
                let witness = GapWitness(
                    start: gap.start, end: gap.end,
                    steps: Int(measured * 1.38), metres: measured,
                    spells: [.init(kind: .walking, start: gap.start, seconds: gap.seconds)])
                let guess = guesser.guess(gap, witness: witness)

                switch guess.verdict {
                case .left:
                    refused += 1
                    let (_, lengths, _) = guesser.candidates(for: gap, paced: measured)
                    print(String(format: "AVENUE %@ %d blocks: left alone (%@) paced %.0f, routes %@",
                                 place, blocks, guess.reason, measured,
                                 lengths.map { String(format: "%.0f", $0) }.joined(separator: "/")))
                case .unsure:
                    unsure += 1
                    print(String(format: "AVENUE %@ %d blocks: unsure (%@)",
                                 place, blocks, guess.reason))
                case .filled:
                    filled += 1
                    let truthStreets = Set(edges.map { network.street(of: $0) })
                    let chosen = guesser.streets(of: guess.routes[0])
                    let onIt = chosen.filter { truthStreets.contains($0) }.count
                    let share = Double(onIt) / Double(max(chosen.count, 1))
                    scores.append(share)
                    if share >= 0.8 { right += 1 }
                    print(String(format: "AVENUE %@ %d blocks: filled, %.0f%% on the avenue",
                                 place, blocks, share * 100))
                }
            }
        }
        print("AVENUE totals: \(filled) filled, \(unsure) unsure, \(refused) left alone")
        guard filled > 0 else {
            XCTFail("a straight avenue is the easy case and none was filled in")
            return
        }
        let average = scores.reduce(0, +) / Double(scores.count)
        print(String(format: "AVENUE accuracy: %d/%d right, %.1f%% average",
                     right, filled, average * 100))
        XCTAssertGreaterThanOrEqual(average, 0.9,
                                    "walking straight up an avenue should come back as that avenue")
    }

    /// The bug itself, stated directly: a street and its own pavements
    /// must collapse to one route.
    func testAStreetAndItsPavementsAreOneRoute() throws {
        let network = try network()
        let guesser = RouteGuesser(network: network)
        let seed = GeoCoordinate(latitude: 40.6815, longitude: -73.9771)
        guard let edges = avenue(in: network, from: seed, blocks: 6) else {
            throw XCTSkip("no long named street near the seed")
        }
        let streets = Set(guesser.streets(of: edges))
        XCTAssertEqual(streets.count, 1,
                       "every edge of one street collapses to one street id")

        // And a sidewalk resolves to the same street as its roadway.
        for edge in edges {
            let e = network.edges[Int(edge)]
            if e.parent >= 0, e.parent != edge {
                XCTAssertEqual(network.street(of: edge), network.street(of: e.parent))
            }
        }
    }
}

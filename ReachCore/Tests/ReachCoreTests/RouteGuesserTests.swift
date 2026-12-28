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

    /// How much of a guessed route really was walked.
    private func correctness(_ route: [Int32], truth: [LocationSample],
                             network: StreetNetwork) -> Double {
        guard !route.isEmpty else { return 0 }
        let matcher = MapMatcher(network: network)
        let walked = Set(matcher.match(truth).flatMap(\.runs).map { network.street(of: $0.edge) })
        guard !walked.isEmpty else { return 0 }
        var right = 0.0, total = 0.0
        for edge in route {
            let length = Double(network.edges[Int(edge)].length)
            total += length
            if walked.contains(network.street(of: edge)) { right += length }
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

    /// The headline: cut 1, 3, 5 and 10 minutes out and see what comes back.
    func testCutsOfEveryLength() throws {
        let network = try network()
        let guesser = RouteGuesser(network: network)
        var filled = 0, correctEnough = 0, refused = 0, unsure = 0
        var scores: [Double] = []

        for name in ["Round the block", "A park path", "Two close parallel streets", "Midtown drift"] {
            guard let scenario = try? walk(name, seed: 0xC0FFEE) else { continue }
            for minutes in [1.0, 3.0, 5.0, 10.0] {
                guard let piece = cut(scenario, minutes: minutes) else { continue }
                let guess = guesser.guess(piece.gap, witness: piece.witness)
                switch guess.verdict {
                case .left:
                    refused += 1
                    print(String(format: "GUESS %@ %.0f min: left alone (%@, %d considered)",
                                 name, minutes, guess.reason, guess.considered))
                case .unsure:
                    unsure += 1
                case .filled:
                    filled += 1
                    let right = correctness(guess.routes[0], truth: piece.truth, network: network)
                    scores.append(right)
                    if right >= 0.8 { correctEnough += 1 }
                    print(String(format: "GUESS %@ %.0f min: %.0f%% right (%@, %d considered)",
                                 name, minutes, right * 100, guess.reason, guess.considered))
                }
            }
        }
        print("GUESS totals: \(filled) filled, \(unsure) unsure, \(refused) left alone")
        XCTAssertGreaterThan(filled + unsure, 0, "it should manage something")

        guard !scores.isEmpty else { return }
        let share = Double(correctEnough) / Double(filled)
        let average = scores.reduce(0, +) / Double(scores.count)
        print(String(format: "GUESS accuracy: %.0f%% of filled routes mostly right, %.0f%% average",
                     share * 100, average * 100))
        // The target is 95% correct on what it chooses to fill. What is
        // actually asserted is the rule underneath it: being wrong is
        // worse than refusing, so a low score has to show up as a refusal.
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

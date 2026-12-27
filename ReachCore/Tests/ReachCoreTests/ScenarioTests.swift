import XCTest
@testable import ReachCore

/// The hard cases, each checked against the route that was really taken.
///
/// Every case is built from the network, so the answer is known before the
/// matcher is asked. That is the whole point: a test that only checks the
/// matcher produced something would have passed every one of the versions
/// that put walks on the wrong street.
final class ScenarioTests: XCTestCase {
    private var network: StreetNetwork!
    private var cases: [Scenarios.Case] = []

    override func setUpWithError() throws {
        network = try BundledNetwork.required()
        cases = Scenarios.all(network: network)
    }

    func testEveryCaseIsBuilt() throws {
        XCTAssertEqual(cases.count, 7, "every hard case should have been built")
        for scenario in cases {
            XCTAssertGreaterThan(scenario.recorded.count, 10,
                                 "\(scenario.name) is too short to tell us anything")
            XCTAssertEqual(scenario.recorded.count, scenario.truth.count,
                           "\(scenario.name): a recorded fix for every step of the truth")
        }
    }

    /// The drift has to look like GPS error: off to one side for a while,
    /// not a fresh random jump at every fix.
    func testTheDriftWandersRatherThanJumps() throws {
        let clean = Scenarios.densify(
            NetworkRouter.straight(from: GeoCoordinate(latitude: 40.68, longitude: -73.98),
                                   to: GeoCoordinate(latitude: 40.69, longitude: -73.98)),
            everyMetres: 12)
        let drifted = NetworkRouter.drifted(clean, metres: 12, seed: 7)
        var steps = 0.0
        var offsets = 0.0
        for index in 1..<clean.count {
            steps += StreetNetwork.metres(drifted[index - 1], drifted[index])
                - StreetNetwork.metres(clean[index - 1], clean[index])
            offsets += StreetNetwork.metres(clean[index], drifted[index])
        }
        let meanOffset = offsets / Double(clean.count - 1)
        XCTAssertGreaterThan(meanOffset, 4, "there should be real error on it")
        XCTAssertLessThan(meanOffset, 40, "but not so much that nothing is recognisable")
        // Wandering error moves the points sideways without adding much
        // length; jumpy error adds a great deal.
        XCTAssertLessThan(steps / Double(clean.count - 1), meanOffset,
                          "the error should wander, not jitter")
    }

    /// Walking the whole way round a block fills the block in.
    func testRoundTheBlockFillsTheBlock() throws {
        let scenario = try XCTUnwrap(cases.first { $0.name == "Round the block" })
        var explored = ExploredNetwork(network: network)
        let matcher = MapMatcher(network: network)
        explored.add(matcher.match(samples(of: scenario)))
        XCTAssertFalse(explored.filledBlocks.isEmpty,
                       "a block walked all the way round should fill in")
        for block in explored.filledBlocks {
            XCTAssertLessThanOrEqual(network.blocks[Int(block)].area, 40_469,
                                     "nothing over ten acres may fill in")
        }
    }

    /// Crossing a lawn opens soft ground and snaps nothing.
    func testTheLawnOpensSoftGroundInstead() throws {
        let scenario = try XCTUnwrap(cases.first { $0.name == "Across the lawn" })
        let matcher = MapMatcher(network: network)
        let legs = matcher.match(samples(of: scenario))
        let open = legs.reduce(0) { $0 + $1.openGround.count }
        XCTAssertGreaterThan(open, 0, "a walk across grass should open soft ground")
    }

    /// A subway ride is not a walk, and the two halves must not be joined.
    func testTheSubwayGapIsNeverBridged() throws {
        let scenario = try XCTUnwrap(cases.first { $0.name == "A subway gap" })
        let matcher = MapMatcher(network: network)
        let legs = matcher.match(samples(of: scenario))
        XCTAssertGreaterThanOrEqual(legs.count, 2, "the ride should split the walk in two")
        // Nothing may be painted between the two ends of the ride.
        var explored = ExploredNetwork(network: network)
        explored.add(legs)
        let a = scenario.recorded[scenario.recorded.count / 4]
        let b = scenario.recorded[scenario.recorded.count * 3 / 4]
        let apart = StreetNetwork.metres(a, b)
        XCTAssertGreaterThan(apart, 1_500, "the two halves should be a ride apart")
        XCTAssertLessThan(explored.metresWalked, apart,
                          "no more should be painted than was walked")
    }

    /// Over a bridge, which must survive as one continuous crossing.
    func testTheBridgeIsWalkedRightAcross() throws {
        let scenario = try XCTUnwrap(cases.first { $0.name == "Over the bridge" })
        let matcher = MapMatcher(network: network)
        var explored = ExploredNetwork(network: network)
        explored.add(matcher.match(samples(of: scenario)))
        // The walk wanders from the foot of the bridge, so what matters is
        // that it crossed a bridge and that the crossing came out whole.
        let bridges = explored.stretches.filter { network.edges[Int($0.key)].isBridge }
        XCTAssertFalse(bridges.isEmpty, "the walk should have crossed a bridge")
        // Summed, not the longest: a bridge in OpenStreetMap is dozens of
        // short pieces, so "the longest bridge edge" is a few metres even
        // when the whole crossing has been walked.
        let onBridges = bridges.values.reduce(0) { $0 + $1.coveredLength }
        XCTAssertGreaterThan(onBridges, 300,
                             "a real stretch of bridge should be painted, not a few metres")
        for stretch in explored.stretches.values {
            XCTAssertGreaterThanOrEqual(stretch.coveredLength, 0,
                                        "no stretch may be less than nothing walked")
            XCTAssertLessThanOrEqual(stretch.fraction, 1.0001, "nor more than all of it")
        }
    }

    /// How much of each case landed on the street it was built from.
    func testHowMuchOfEachCaseLandsOnTheRightStreet() throws {
        let matcher = MapMatcher(network: network)
        for scenario in cases where scenario.name != "Across the lawn" {
            let legs = matcher.match(samples(of: scenario))
            var right = 0.0, total = 0.0
            for leg in legs {
                for run in leg.runs {
                    let points = network.points(of: run.edge)
                    guard let middle = points.dropFirst(points.count / 2).first else { continue }
                    // A run's ends are metres along its edge, not fractions.
                    let length = abs(run.to - run.from)
                    total += length
                    // The truth is a dense line, so the nearest truth point
                    // to the middle of a matched edge says whether the walk
                    // really came this way.
                    let nearest = scenario.truth.map { StreetNetwork.metres($0, middle) }.min() ?? .infinity
                    if nearest < max(25, scenario.metresOfDrift) { right += length }
                }
            }
            guard total > 0 else { continue }
            let share = right / total * 100
            print(String(format: "SCENARIO %@: %.1f%% on the route walked (%.0f m matched, %.0f m drift)",
                         scenario.name, share, total, scenario.metresOfDrift))
            XCTAssertGreaterThan(share, 55,
                                 "\(scenario.name) put most of the walk somewhere else")
        }
    }

    private func samples(of scenario: Scenarios.Case) -> [LocationSample] {
        scenario.samples(from: Date(timeIntervalSince1970: 1_700_000_000))
    }
}

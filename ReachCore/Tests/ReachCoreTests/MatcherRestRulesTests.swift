import XCTest
@testable import ReachCore

/// The two rules the matcher gained for walks broken by a rest.
///
/// Both are tested here directly, on input built to contain exactly the
/// situation each one is about. The field-shaped tests in `WholePathTests`
/// do not reach them: with resting fixes kept the walk arrives in one piece,
/// so there is nothing to join, and the generated indoor drift does not
/// happen to land on a neighbouring street. A rule that only ever runs on
/// real data is a rule nobody has checked, so it is checked here.
final class MatcherRestRulesTests: XCTestCase {
    private func network() throws -> StreetNetwork { try BundledNetwork.required() }
    private let seed = GeoCoordinate(latitude: 40.6815, longitude: -73.9771)

    private func isRoadway(_ edge: Int32, _ network: StreetNetwork) -> Bool {
        let e = network.edges[Int(edge)]
        return e.parent < 0 || e.parent == edge
    }

    /// A chain of connected named blocks.
    private func chain(from seed: GeoCoordinate, blocks: Int,
                       in network: StreetNetwork) throws -> [Int32] {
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
        return edges
    }

    private func points(_ edges: [Int32], _ network: StreetNetwork) -> [GeoCoordinate] {
        var path: [GeoCoordinate] = []
        for edge in edges {
            for point in network.points(of: edge) where path.last != point { path.append(point) }
        }
        return path
    }

    private func fixes(_ path: [GeoCoordinate], from: Double,
                       accuracy: Double = 8) -> [LocationSample] {
        var samples: [LocationSample] = []
        var time = from
        for (index, point) in path.enumerated() {
            if index > 0 { time += Geo.distance(path[index - 1], point) / 1.35 }
            samples.append(LocationSample(timestamp: time, latitude: point.latitude,
                                          longitude: point.longitude,
                                          horizontalAccuracy: accuracy, speed: 1.35,
                                          course: -1))
        }
        return samples
    }

    // MARK: Joining a missing block

    /// Where the fixes stop for a few minutes and start again a block on,
    /// the block between is street that was walked and should be drawn.
    func testAMissingBlockIsJoinedAcrossARest() throws {
        let network = try network()
        let edges = try chain(from: seed, blocks: 5, in: network)
        try XCTSkipIf(edges.count < 5, "no five-block chain near the seed")
        let whole = Scenarios.densify(points(edges, network), everyMetres: 8)

        // Walk the first third, rest with no fixes at all, resume in the
        // last third: the middle is missing from the record entirely.
        let third = whole.count / 3
        let before = fixes(Array(whole[0..<third]), from: 1_000)
        let restEnds = (before.last?.timestamp ?? 1_000) + 240
        let after = fixes(Array(whole[(2 * third)...]), from: restEnds)

        let matcher = MapMatcher(network: network)
        MapMatcher.restsJoined = 0
        let legs = matcher.match(before + after)
        XCTAssertEqual(MapMatcher.restsJoined, 1, "the two halves are joined")
        XCTAssertEqual(legs.count, 1, "and arrive as one walk")

        // The joined middle is drawn, and drawn as an inference.
        var explored = ExploredNetwork(network: network)
        explored.add(legs)
        let drawn = explored.walkedStretches().filter { !$0.intervals.isEmpty }
        let middle = whole[whole.count / 2]
        var nearest = Double.greatestFiniteMagnitude
        for (edge, _) in drawn {
            for point in Scenarios.densify(network.points(of: edge), everyMetres: 8) {
                nearest = min(nearest, Geo.distance(point, middle))
            }
        }
        XCTAssertLessThan(nearest, 25, "the missing block is on the map")
        XCTAssertTrue(legs[0].runs.contains { $0.confidence < 1 },
                      "and it is marked as reasoned, not walked")
    }

    /// Two walks that are nowhere near each other are never joined, however
    /// long the rest between them.
    func testFarApartWalksAreNotJoined() throws {
        let network = try network()
        let here = try chain(from: seed, blocks: 3, in: network)
        let there = try chain(from: GeoCoordinate(latitude: 40.7549, longitude: -73.9840),
                              blocks: 3, in: network)
        let first = fixes(Scenarios.densify(points(here, network), everyMetres: 8), from: 1_000)
        let second = fixes(Scenarios.densify(points(there, network), everyMetres: 8),
                           from: (first.last?.timestamp ?? 0) + 600)

        MapMatcher.restsJoined = 0
        let legs = MapMatcher(network: network).match(first + second)
        XCTAssertEqual(MapMatcher.restsJoined, 0, "nothing joins Brooklyn to Midtown")
        XCTAssertGreaterThan(legs.count, 1, "they stay separate walks")
    }

    /// A join is refused when nobody could have walked that far in the time.
    func testAJoinNeedsTimeEnoughToHaveWalkedIt() throws {
        let network = try network()
        let edges = try chain(from: seed, blocks: 5, in: network)
        try XCTSkipIf(edges.count < 5, "no five-block chain near the seed")
        let whole = Scenarios.densify(points(edges, network), everyMetres: 8)
        let third = whole.count / 3
        let before = fixes(Array(whole[0..<third]), from: 1_000)
        // Only a minute later, with a long block to cross: too far, too fast.
        let after = fixes(Array(whole[(2 * third)...]),
                          from: (before.last?.timestamp ?? 1_000) + 46)
        MapMatcher.restsJoined = 0
        _ = MapMatcher(network: network).match(before + after)
        XCTAssertEqual(MapMatcher.restsJoined, 0,
                       "a block nobody had time to walk is not drawn")
    }

    // MARK: Indoor drift

    /// A short run on a street that touches nothing else in the walk is the
    /// building wandering, not a walk down that street.
    func testADisconnectedShortRunIsDropped() throws {
        let network = try network()
        let edges = try chain(from: seed, blocks: 4, in: network)
        try XCTSkipIf(edges.count < 4, "no four-block chain near the seed")

        // A street near the walk that shares no junction and no name with it.
        let mine = Set(edges)
        let streets = Set(edges.map { network.street(of: $0) })
        var nodes = Set<Int32>()
        for edge in edges {
            nodes.insert(network.edges[Int(edge)].from)
            nodes.insert(network.edges[Int(edge)].to)
        }
        let stranger = try XCTUnwrap(
            network.edges(near: seed, radius: 400).sorted().first { candidate in
                guard isRoadway(candidate, network), !mine.contains(candidate) else { return false }
                guard !streets.contains(network.street(of: candidate)) else { return false }
                let e = network.edges[Int(candidate)]
                return !nodes.contains(e.from) && !nodes.contains(e.to)
            }, "no unconnected street near the seed")

        let matcher = MapMatcher(network: network)
        var leg = MapMatcher.Leg()
        for edge in edges {
            leg.runs.append(MapMatcher.Run(edge: edge, from: 0,
                                           to: Double(network.edges[Int(edge)].length)))
        }
        // Thirty metres of a street nothing else in the walk touches.
        leg.runs.append(MapMatcher.Run(edge: stranger, from: 0, to: 30))

        MapMatcher.driftDropped = 0
        let cleaned = matcher.dropDriftRuns(in: leg)
        XCTAssertEqual(MapMatcher.driftDropped, 1)
        XCTAssertFalse(cleaned.runs.contains { $0.edge == stranger },
                       "the disconnected stretch is not drawn")
        XCTAssertEqual(cleaned.runs.count, edges.count, "and the walk itself is untouched")
    }

    /// A long run on a street of its own is a walk down that street, not
    /// drift, however disconnected it looks.
    func testALongDisconnectedRunIsKept() throws {
        let network = try network()
        let edges = try chain(from: seed, blocks: 4, in: network)
        try XCTSkipIf(edges.count < 4, "no four-block chain near the seed")
        let stranger = try XCTUnwrap(
            network.edges(near: seed, radius: 400).sorted().first {
                isRoadway($0, network) && !edges.contains($0)
                    && Double(network.edges[Int($0)].length) > 120
            })
        var leg = MapMatcher.Leg()
        for edge in edges {
            leg.runs.append(MapMatcher.Run(edge: edge, from: 0,
                                           to: Double(network.edges[Int(edge)].length)))
        }
        leg.runs.append(MapMatcher.Run(edge: stranger, from: 0, to: 120))
        let cleaned = MapMatcher(network: network).dropDriftRuns(in: leg)
        XCTAssertTrue(cleaned.runs.contains { $0.edge == stranger },
                      "a hundred and twenty metres is a walk, not a wobble")
    }
}

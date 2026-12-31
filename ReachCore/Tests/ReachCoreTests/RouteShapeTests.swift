import XCTest
@testable import ReachCore

/// A route drawn on the map has to be one line.
///
/// `points(of:)` runs an edge from its own `from` to its own `to`, which is
/// the direction the street was surveyed in. Nothing about a route says the
/// streets in it were surveyed in the direction they were walked, and about
/// half of them are not — so appending their points one street after
/// another gives a line that runs up a block, jumps back to where that
/// block started, and runs up the next. On screen it is a zigzag; in the
/// stored shape it is a claim about ground nobody covered.
///
/// These tests measure the one thing that catches it without knowing which
/// streets are stored which way round: the length of the line as drawn
/// against the length of the streets it is made of. One reversed street
/// adds twice its own length to the line, so the two numbers only agree
/// when every street is the right way round.
final class RouteShapeTests: XCTestCase {
    private func network() throws -> StreetNetwork { try BundledNetwork.required() }

    private let seed = GeoCoordinate(latitude: 40.6815, longitude: -73.9771)

    /// A run of connected streets from a seed, as edge numbers.
    private func route(in network: StreetNetwork, blocks: Int,
                       from seed: GeoCoordinate) throws -> [Int32] {
        let start = try XCTUnwrap(network.edges(near: seed, radius: 300).sorted()
            .first { network.name(of: $0) != nil })
        var edges = [start]
        var node = network.edges[Int(start)].to
        while edges.count < blocks {
            guard let next = network.outgoing(node).sorted().first(where: {
                !edges.contains($0) && network.name(of: $0) != nil
            }) else { break }
            edges.append(next)
            let e = network.edges[Int(next)]
            node = e.from == node ? e.to : e.from
        }
        guard edges.count >= 2 else { throw XCTSkip("no run near the seed") }
        return edges
    }

    private func drawnLength(_ shape: [GeoCoordinate]) -> Double {
        zip(shape, shape.dropFirst()).reduce(0) { $0 + Geo.distance($1.0, $1.1) }
    }

    private func longestStep(_ shape: [GeoCoordinate]) -> Double {
        zip(shape, shape.dropFirst()).map { Geo.distance($0, $1) }.max() ?? 0
    }

    /// The longest street in a route.
    ///
    /// No step in a correctly laid out line can be longer than this: a
    /// straight block is stored as its two ends, so one step may be a whole
    /// street, and never more than one.
    private func longestStreet(_ route: [Int32], in network: StreetNetwork) -> Double {
        route.map { Double(network.edges[Int($0)].length) }.max() ?? 0
    }

    /// The streets in a route, as drawn, add up to the route's own length.
    func testARouteIsDrawnAsOneLine() throws {
        let network = try network()
        let guesser = RouteGuesser(network: network)
        for blocks in [2, 3, 5, 8] {
            let route = try route(in: network, blocks: blocks, from: seed)
            let shape = network.shape(of: route)
            XCTAssertGreaterThan(shape.count, 1)
            let drawn = drawnLength(shape)
            let streets = guesser.length(of: route)
            print(String(format: "SHAPE %d blocks: %.0f m of street drawn as %.0f m",
                         route.count, streets, drawn))
            XCTAssertEqual(drawn, streets, accuracy: max(5, streets * 0.02),
                           "the line has to be as long as the streets it is made of")
            XCTAssertLessThanOrEqual(longestStep(shape),
                                     longestStreet(route, in: network) + 1,
                                     "no step in a line may be longer than a street")
        }
    }

    /// Walked the other way, the same streets still make one line.
    func testARouteWalkedBackwardsIsAlsoOneLine() throws {
        let network = try network()
        let guesser = RouteGuesser(network: network)
        let route = Array(try route(in: network, blocks: 5, from: seed).reversed())
        let shape = network.shape(of: route)
        let drawn = drawnLength(shape)
        XCTAssertEqual(drawn, guesser.length(of: route),
                       accuracy: max(5, guesser.length(of: route) * 0.02))
    }

    /// The measurement can see the fault it was written for.
    ///
    /// Without this the two tests above pass on a network whose streets all
    /// happen to run the same way, and prove nothing at all. Appending the
    /// points raw is exactly what the code used to do, and on a real run of
    /// city blocks it has to come out visibly longer.
    func testAppendingThePointsRawDrawsAZigzag() throws {
        let network = try network()
        let guesser = RouteGuesser(network: network)
        let route = try route(in: network, blocks: 8, from: seed)
        var raw: [GeoCoordinate] = []
        for edge in route {
            for point in network.points(of: edge) where raw.last != point { raw.append(point) }
        }
        let streets = guesser.length(of: route)
        let rawDrawn = drawnLength(raw)
        let oriented = drawnLength(network.shape(of: route))
        print(String(format: "SHAPE raw: %.0f m of street drawn as %.0f m raw, %.0f m oriented",
                     streets, rawDrawn, oriented))
        XCTAssertGreaterThan(rawDrawn, streets * 1.2,
                             "the old way has to be visibly longer, or this proves nothing")
        XCTAssertEqual(oriented, streets, accuracy: max(5, streets * 0.02),
                       "and laying the streets out in walking order has to fix it")
    }

    /// A single street may be walked either way, and the end the walk
    /// started from decides which.
    func testOneStreetIsDrawnFromTheEndTheWalkBeganAt() throws {
        let network = try network()
        let edge = try route(in: network, blocks: 2, from: seed)[0]
        let e = network.edges[Int(edge)]
        let head = network.nodes[Int(e.from)], tail = network.nodes[Int(e.to)]
        let forwards = network.shape(of: [edge], startingNear: head)
        let backwards = network.shape(of: [edge], startingNear: tail)
        XCTAssertEqual(Geo.distance(try XCTUnwrap(forwards.first), head), 0, accuracy: 1)
        XCTAssertEqual(Geo.distance(try XCTUnwrap(backwards.first), tail), 0, accuracy: 1)
        XCTAssertEqual(forwards.count, backwards.count)
        XCTAssertEqual(drawnLength(forwards), drawnLength(backwards), accuracy: 1)
    }

    /// A line drawn by a finger is a line too.
    func testADrawnLineHasNoJumps() throws {
        let network = try network()
        let guesser = RouteGuesser(network: network)
        let route = try route(in: network, blocks: 6, from: seed)
        // Tap the junctions along the run, which is what tapping corners is.
        var taps: [GeoCoordinate] = []
        for edge in route {
            let e = network.edges[Int(edge)]
            for node in [e.from, e.to] where taps.last != network.nodes[Int(node)] {
                taps.append(network.nodes[Int(node)])
            }
        }
        let drawn = try XCTUnwrap(guesser.draw(through: taps))
        let line = drawnLength(drawn.shape)
        print(String(format: "SHAPE drawn: %.0f m of street drawn as %.0f m",
                     drawn.metres, line))
        XCTAssertEqual(line, drawn.metres, accuracy: max(5, drawn.metres * 0.02),
                       "a drawn line has to be as long as the streets under it")
        XCTAssertLessThanOrEqual(longestStep(drawn.shape),
                                 longestStreet(drawn.route, in: network) + 1,
                                 "no step in a line may be longer than a street")
    }

    /// Every route put in front of somebody is drawn as one line.
    func testOfferedRoutesAreDrawnAsOneLine() throws {
        let network = try network()
        let guesser = RouteGuesser(network: network)
        let route = try route(in: network, blocks: 5, from: seed)
        var path: [GeoCoordinate] = []
        for edge in route {
            for point in network.points(of: edge) where path.last != point { path.append(point) }
        }
        let metres = guesser.length(of: route)
        let gap = Gap(before: LocationSample(timestamp: 1_000,
                                            latitude: network.nodes[Int(network.edges[Int(route[0])].from)].latitude,
                                            longitude: network.nodes[Int(network.edges[Int(route[0])].from)].longitude,
                                            horizontalAccuracy: 10, speed: -1, course: -1),
                      after: LocationSample(timestamp: 1_000 + metres / 1.35,
                                            latitude: path[path.count - 1].latitude,
                                            longitude: path[path.count - 1].longitude,
                                            horizontalAccuracy: 10, speed: -1, course: -1))
        let witness = GapWitness(
            start: gap.start, end: gap.end,
            steps: Int(metres * 1.38), metres: metres,
            spells: [.init(kind: .walking, start: gap.start, seconds: gap.seconds)])
        let suggestion = guesser.suggest(gap, witness: witness)
        try XCTSkipIf(suggestion.routes.isEmpty, "nothing offered for this gap")
        for (index, offered) in suggestion.routes.enumerated() {
            let shape = network.shape(of: offered, startingNear: gap.before.coordinate)
            XCTAssertEqual(drawnLength(shape), suggestion.lengths[index],
                           accuracy: max(5, suggestion.lengths[index] * 0.02),
                           "offered route \(index + 1) is drawn as a zigzag")
        }
    }
}

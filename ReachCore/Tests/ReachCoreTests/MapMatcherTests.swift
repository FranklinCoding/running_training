import XCTest
@testable import ReachCore

/// Matching walks to the streets they were walked on.
///
/// The question these have to answer is not "did it produce something" but
/// "did it produce the right thing", so most of them walk a route whose
/// streets are known by name and then check the names that came back.
final class MapMatcherTests: XCTestCase {
    private func network() throws -> StreetNetwork { try BundledNetwork.required() }

    /// Walks a straight line between two coordinates at a walking pace,
    /// adding drift of a given size. The drift is deterministic, because a
    /// test that fails one run in ten teaches nobody anything.
    func walk(_ from: GeoCoordinate, _ to: GeoCoordinate, drift: Double,
              seconds: Double = 3, start: Double = 1_000_000, speed: Double = 1.35,
              seed: UInt64 = 42) -> [LocationSample] {
        let metres = Geo.distance(from, to)
        let count = max(2, Int(metres / (speed * seconds)))
        var generator = Wobble(seed: seed)
        var samples: [LocationSample] = []
        for step in 0...count {
            let fraction = Double(step) / Double(count)
            let exact = Geo.interpolate(from, to, fraction: fraction)
            let (north, east) = generator.nudge(drift)
            let drifted = offset(exact, north: north, east: east)
            let course = atan2((to.longitude - from.longitude) * cos(from.latitude * .pi / 180),
                               to.latitude - from.latitude) * 180 / .pi
            samples.append(LocationSample(
                timestamp: start + Double(step) * seconds,
                latitude: drifted.latitude, longitude: drifted.longitude,
                horizontalAccuracy: max(4, drift),
                speed: speed,
                course: course < 0 ? course + 360 : course))
        }
        return samples
    }

    /// The names the match came back with, strongest first.
    func names(_ legs: [MapMatcher.Leg], _ network: StreetNetwork) -> [String] {
        var metres: [String: Double] = [:]
        for leg in legs {
            for run in leg.runs {
                guard let name = network.name(of: run.edge) else { continue }
                metres[name, default: 0] += run.to - run.from
            }
        }
        return metres.sorted { $0.value > $1.value }.map(\.key)
    }

    // MARK: A walk down one street

    func testAWalkDownOneStreetStaysOnIt() throws {
        let network = try network()
        let matcher = MapMatcher(network: network)
        // Bergen Street, Brooklyn: the 220 m block between 5th Avenue and
        // Flatbush, taken from the network's own geometry rather than from
        // my reading of a map.
        let samples = walk(GeoCoordinate(latitude: 40.681524, longitude: -73.977124),
                           GeoCoordinate(latitude: 40.682442, longitude: -73.979445),
                           drift: 6)
        let legs = matcher.match(samples)
        XCTAssertEqual(legs.count, 1, "one walk, one leg")
        let found = names(legs, network)
        XCTAssertFalse(found.isEmpty, "the walk should land on named streets")
        XCTAssertEqual(found.first, "Bergen Street",
                       "most of the walk was on Bergen Street; got \(found.prefix(4))")
    }

    func testTwoCloseParallelStreetsAreNotConfused() throws {
        let network = try network()
        let matcher = MapMatcher(network: network)
        // Park Slope's side streets are about 80 m apart, and their sidewalks
        // 20 m from their roadway, which is what nearest-point matching gets
        // wrong. Walk the length of one with drift big enough to reach the
        // other's sidewalk.
        let samples = walk(GeoCoordinate(latitude: 40.67100, longitude: -73.98430),
                           GeoCoordinate(latitude: 40.66880, longitude: -73.98000),
                           drift: 14)
        let found = names(matcher.match(samples), network)
        XCTAssertFalse(found.isEmpty)
        // Whatever street it picked, it should have stayed on one: a zigzag
        // across two comes back with both at similar lengths.
        var metres: [String: Double] = [:]
        for leg in matcher.match(samples) {
            for run in leg.runs {
                guard let name = network.name(of: run.edge) else { continue }
                metres[name, default: 0] += run.to - run.from
            }
        }
        let ordered = metres.sorted { $0.value > $1.value }
        if ordered.count > 1 {
            XCTAssertGreaterThan(ordered[0].value, ordered[1].value * 2.5,
                                 "one street should dominate, not two; got \(ordered.prefix(3))")
        }
    }

    // MARK: Gaps

    func testASubwayRideIsNeverJoined() throws {
        let network = try network()
        let matcher = MapMatcher(network: network)
        // Walk in Park Slope, disappear, reappear in Midtown eleven minutes
        // later. Nothing may be drawn in between, and certainly nothing
        // under the river.
        var samples = walk(GeoCoordinate(latitude: 40.67100, longitude: -73.98430),
                           GeoCoordinate(latitude: 40.67000, longitude: -73.98200),
                           drift: 6, start: 1_000_000)
        samples += walk(GeoCoordinate(latitude: 40.75400, longitude: -73.98700),
                        GeoCoordinate(latitude: 40.75600, longitude: -73.98500),
                        drift: 6, start: 1_000_700)

        let legs = matcher.match(samples)
        XCTAssertEqual(legs.count, 2, "two walks with a ride in between")

        // No run in either leg may be in the water or in the wrong borough.
        for leg in legs {
            for run in leg.runs {
                let points = network.points(of: run.edge)
                let latitude = points[0].latitude
                XCTAssertTrue(latitude < 40.70 || latitude > 40.74,
                              "nothing should be drawn between the two walks")
            }
        }
    }

    func testAGapInTimeWithoutMovingIsStillOneWalk() throws {
        let network = try network()
        var matcher = MapMatcher(network: network)
        matcher.configuration.gapSeconds = 45
        // Standing still for half a minute — a red light, a shop — is not a
        // new walk.
        var samples = walk(GeoCoordinate(latitude: 40.68078, longitude: -73.97750),
                           GeoCoordinate(latitude: 40.68150, longitude: -73.97930),
                           drift: 5, start: 1_000_000)
        let last = samples[samples.count - 1]
        samples += walk(GeoCoordinate(latitude: last.latitude, longitude: last.longitude),
                        GeoCoordinate(latitude: 40.68230, longitude: -73.98130),
                        drift: 5, start: last.timestamp + 30)
        XCTAssertEqual(matcher.legs(of: samples).count, 1)
    }

    // MARK: Off the network

    func testCrossingALawnOpensGroundInsteadOfSnapping() throws {
        let network = try network()
        let matcher = MapMatcher(network: network)
        // Across the open grass of the Long Meadow. Rather than trust my own
        // reading of where the grass is, the open ground is found in the
        // network: the point inside the meadow furthest from any way at all.
        let middle = try XCTUnwrap(openGround(in: network,
                                              south: 40.6630, north: 40.6680,
                                              west: -73.9740, east: -73.9690))
        XCTAssertGreaterThan(middle.clearance, 55,
                             "the Long Meadow really is open ground")
        let samples = walk(offset(middle.point, north: -45), offset(middle.point, north: 45),
                           drift: 5)
        let legs = matcher.match(samples)
        XCTAssertEqual(legs.count, 1)
        XCTAssertFalse(legs[0].openGround.isEmpty,
                       "a walk across a lawn should open ground, not snap to a path")
        // And what it opened is where the walking was, not a tidied version
        // of it: the fixes come through as they were recorded.
        let ground = legs[0].openGround.flatMap { $0 }
        XCTAssertGreaterThan(ground.count, 5)
        for point in ground {
            XCTAssertEqual(point.latitude, middle.point.latitude, accuracy: 0.002)
            XCTAssertEqual(point.longitude, middle.point.longitude, accuracy: 0.002)
        }
        // Nothing was snapped: a lawn is not a path.
        XCTAssertTrue(legs[0].runs.isEmpty, "a lawn should not snap to anything")
    }

    /// The point in a box that is furthest from any way, and how far that is.
    /// Used to find real open ground instead of guessing at it.
    func openGround(in network: StreetNetwork, south: Double, north: Double,
                    west: Double, east: Double) -> (point: GeoCoordinate, clearance: Double)? {
        var best: (GeoCoordinate, Double)?
        var latitude = south
        while latitude <= north {
            var longitude = west
            while longitude <= east {
                let point = GeoCoordinate(latitude: latitude, longitude: longitude)
                var nearest = Double.greatestFiniteMagnitude
                for edge in network.edges(near: point, radius: 150) {
                    nearest = min(nearest, network.closest(on: edge, to: point).distance)
                }
                // Somewhere with nothing within 150 m is off the map
                // altogether — the middle of the harbour — not a lawn.
                if nearest < 150, best == nil || nearest > best!.1 { best = (point, nearest) }
                longitude += 0.00025
            }
            latitude += 0.00025
        }
        return best.map { (point: $0.0, clearance: $0.1) }
    }

    func testAWalkOnAPathDoesNotOpenGround() throws {
        let network = try network()
        let matcher = MapMatcher(network: network)
        // A real park path, walked along its own geometry: the longest path
        // in Prospect Park, whichever that is. Walking a path should snap to
        // it, not open a field around it.
        var longest: (edge: Int32, length: Double)?
        for (index, edge) in network.edges.enumerated() where edge.kind == .path {
            let point = network.points(of: Int32(index))[0]
            guard point.latitude > 40.648, point.latitude < 40.676,
                  point.longitude > -73.975, point.longitude < -73.959 else { continue }
            if longest == nil || edge.length > longest!.length {
                longest = (Int32(index), edge.length)
            }
        }
        let path = try XCTUnwrap(longest, "Prospect Park should have paths")
        let points = network.points(of: path.edge)
        let samples = walk(points[0], points[points.count - 1], drift: 5)

        let legs = matcher.match(samples)
        XCTAssertFalse(legs.isEmpty)
        XCTAssertFalse(legs[0].runs.isEmpty, "a walk on a path should find the path")
        // And it found that path, not a different one.
        let walked = Set(legs[0].runs.map(\.edge))
        XCTAssertTrue(walked.contains(path.edge),
                      "the path walked should be the path matched")
    }

    // MARK: Drift

    func testMidtownDriftStillFindsTheAvenue() throws {
        let network = try network()
        let matcher = MapMatcher(network: network)
        // Sixth Avenue in the fifties, where the towers put twenty-five
        // metres of error on every fix and the phone says so.
        let samples = walk(GeoCoordinate(latitude: 40.76100, longitude: -73.97880),
                           GeoCoordinate(latitude: 40.76400, longitude: -73.97660),
                           drift: 22)
        let legs = matcher.match(samples)
        XCTAssertFalse(legs.isEmpty, "a drifting walk should still match")
        XCTAssertFalse(legs[0].runs.isEmpty)
        XCTAssertGreaterThan(legs[0].confidence, 0.6,
                             "most of a drifting walk should still find streets")
    }

    // MARK: The real recorded walks

    func testTheBarclaysWalkMatchesFlatbush() throws {
        let network = try network()
        let matcher = MapMatcher(network: network)
        let samples = try Fixture.samples("WalkBarclaysToGrandArmyPlaza")
        let legs = matcher.match(samples)
        XCTAssertFalse(legs.isEmpty)
        let found = names(legs, network)
        XCTAssertTrue(found.contains("Flatbush Avenue"),
                      "the walk goes up Flatbush; got \(found.prefix(6))")
    }

    func testTheSubwayGapWalkStaysInTwoPieces() throws {
        let network = try network()
        let matcher = MapMatcher(network: network)
        let samples = try Fixture.samples("WalkSubwayGapWalk")
        XCTAssertGreaterThanOrEqual(matcher.legs(of: samples).count, 2,
                                    "the gap is the point of this walk")
    }
}

/// A small, repeatable wobble, so "with drift" means the same thing twice.
struct Wobble {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 6_364_136_223_846_793_005 &+ 1 }

    private mutating func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 11) / Double(1 << 53)
    }

    /// Two numbers roughly normally distributed, scaled to metres.
    ///
    /// The sum of four uniforms has a standard deviation of 1/3, so the
    /// result's deviation is a third of `metres`, not `metres`. Anything
    /// that wants the figure it asked for should use `gaussian` below.
    mutating func nudge(_ metres: Double) -> (north: Double, east: Double) {
        let a = next(), b = next(), c = next(), d = next()
        return ((a + b + c + d - 2) * metres, (next() + next() + next() + next() - 2) * metres)
    }

    /// Somewhere between nought and one.
    mutating func unit() -> Double { next() }

    /// A normal deviate with a standard deviation of one, by Box–Muller.
    mutating func gaussian() -> Double {
        let u = Swift.max(1e-12, next())
        let v = next()
        return (-2 * Foundation.log(u)).squareRoot() * Foundation.cos(2 * Double.pi * v)
    }
}


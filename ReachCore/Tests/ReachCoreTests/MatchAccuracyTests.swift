import XCTest
@testable import ReachCore

/// How often the match puts the walk on the street it was really on.
///
/// The only honest way to answer that is to know the answer in advance, so
/// these build walks along routes taken from the network itself, add drift of
/// a size the phone really produces, and then ask what fraction of the
/// matched walking came back on the streets it started from.
///
/// Brooklyn and Midtown are measured apart because they are different
/// problems. Brooklyn's side streets are close together and its sidewalks are
/// mapped on both sides, so the risk is picking the wrong one of several
/// plausible streets. Midtown's towers put twenty-five metres of error on a
/// fix, so the risk is having no idea at all. A single number across both
/// would hide whichever is worse.
final class MatchAccuracyTests: XCTestCase {
    /// Where a street is identified by: the stretch of roadway it belongs to,
    /// so walking the sidewalk counts as walking the street, and walking the
    /// far sidewalk of the same block counts too.
    private func street(_ edge: Int32, _ network: StreetNetwork) -> Int32 {
        let parent = network.edges[Int(edge)].parent
        return parent >= 0 ? parent : edge
    }

    /// A route through the network: a few hundred metres of connected edges,
    /// chosen the way somebody walking would, which is to say without
    /// doubling back at every corner.
    private func route(from node: Int32, metres: Double, in network: StreetNetwork,
                       seed: UInt64) -> [Int32] {
        var generator = Wobble(seed: seed)
        var edges: [Int32] = []
        var at = node
        var cameFrom: Int32 = -1
        var walked = 0.0
        while walked < metres {
            let choices = network.outgoing(at).filter { edge in
                edge != cameFrom
                    // Stairs and crossings are fine to walk but make for a
                    // route that is mostly corners; a route of them tests the
                    // geometry rather than the matching.
                    && network.edges[Int(edge)].length > 15
            }
            guard !choices.isEmpty else { break }
            let pick = choices[Int(generator.unit() * Double(choices.count)) % choices.count]
            edges.append(pick)
            walked += network.edges[Int(pick)].length
            cameFrom = pick
            at = network.other(pick, from: at)
        }
        return edges
    }

    /// Fixes along a route, at a walking pace, with drift.
    private func fixes(along route: [Int32], in network: StreetNetwork,
                       drift: Double, seed: UInt64) -> [LocationSample] {
        var generator = Wobble(seed: seed &+ 99)
        var samples: [LocationSample] = []
        var time = 1_000_000.0
        var previous: GeoCoordinate?
        for edge in route {
            var points = network.points(of: edge)
            // Join the geometry end to end rather than jumping: whichever end
            // is nearer the last point is where this edge starts.
            if let previous, points.count >= 2,
               StreetNetwork.metres(points[points.count - 1], previous)
                < StreetNetwork.metres(points[0], previous) {
                points.reverse()
            }
            for step in 1..<max(2, points.count) {
                let a = points[step - 1], b = points[min(step, points.count - 1)]
                let metres = StreetNetwork.metres(a, b)
                let count = max(1, Int(metres / 4))
                for piece in 0..<count {
                    let exact = Geo.interpolate(a, b, fraction: Double(piece) / Double(count))
                    let (north, east) = generator.nudge(drift / 2)
                    let drifted = offset(exact, north: north, east: east)
                    let bearing = atan2((b.longitude - a.longitude) * cos(a.latitude * .pi / 180),
                                        b.latitude - a.latitude) * 180 / .pi
                    samples.append(LocationSample(
                        timestamp: time, latitude: drifted.latitude, longitude: drifted.longitude,
                        horizontalAccuracy: max(5, drift),
                        speed: 1.35, course: bearing < 0 ? bearing + 360 : bearing))
                    time += 3
                }
            }
            previous = points.last
        }
        return samples
    }

    /// Runs a batch of walks in a part of the city and reports how much of the
    /// matched walking landed on the right street.
    private func measure(_ label: String, south: Double, north: Double,
                         west: Double, east: Double, drift: Double,
                         walks: Int = 25) throws -> Double {
        let network = try BundledNetwork.required()

        // Starting points: junctions inside the box, taken at a fixed stride
        // so the same walks are measured every run.
        var starts: [Int32] = []
        var index = 0
        // Every tenth junction in the box, so the walks are spread over the
        // whole neighbourhood rather than clustered at one corner of it, and
        // the same ones every run.
        var seen = 0
        while index < network.nodes.count, starts.count < walks * 3 {
            let node = network.nodes[index]
            if node.latitude > south, node.latitude < north,
               node.longitude > west, node.longitude < east,
               network.outgoing(Int32(index)).count >= 3 {
                seen += 1
                if seen % 10 == 0 { starts.append(Int32(index)) }
            }
            index += 1
        }
        try XCTSkipIf(starts.count < walks, "not enough of \(label) in the network")

        let matcher = MapMatcher(network: network)
        var rightMetres = 0.0
        var allMetres = 0.0
        var walksMeasured = 0

        for (number, start) in starts.prefix(walks * 3).enumerated() {
            guard walksMeasured < walks else { break }
            let truth = route(from: start, metres: 500, in: network, seed: UInt64(number) &+ 1)
            guard truth.count >= 3 else { continue }
            let truthStreets = Set(truth.map { street($0, network) })

            let samples = fixes(along: truth, in: network, drift: drift, seed: UInt64(number))
            guard samples.count >= 10 else { continue }
            walksMeasured += 1

            for leg in matcher.match(samples) {
                for run in leg.runs {
                    let metres = run.to - run.from
                    allMetres += metres
                    if truthStreets.contains(street(run.edge, network)) { rightMetres += metres }
                }
                // Open ground is not wrong, but it is not right either: a walk
                // down a street that came back as a field has failed, so it
                // counts against the score.
                for ground in leg.openGround {
                    for step in 1..<max(2, ground.count) {
                        allMetres += StreetNetwork.metres(ground[step - 1], ground[step])
                    }
                }
            }
        }

        let score = allMetres > 0 ? rightMetres / allMetres : 0
        print(String(format: "ACCURACY %@: %.1f%% of matched walking on the right street "
                     + "(%d walks, %.0f m of drift, %.0f m matched)",
                     label as NSString, score * 100, walksMeasured, drift, allMetres))
        return score
    }

    func testAccuracyInBrooklyn() throws {
        // Park Slope, Prospect Heights, Boerum Hill: a grid of close side
        // streets with sidewalks mapped on both sides.
        let score = try measure("Brooklyn", south: 40.665, north: 40.690,
                                west: -73.995, east: -73.965, drift: 8)
        XCTAssertGreaterThan(score, 0.90,
                             "a walk on an ordinary Brooklyn street should land on it")
    }

    func testAccuracyInMidtown() throws {
        // Midtown Manhattan, where the buildings are tallest and the fixes
        // are worst.
        let score = try measure("Midtown", south: 40.750, north: 40.765,
                                west: -73.995, east: -73.975, drift: 22)
        // Lower, and honestly so: with twenty-five metres of error on every
        // fix, the avenue is often the only thing that can be certain.
        XCTAssertGreaterThan(score, 0.75,
                             "even in Midtown most of a walk should land on the right street")
    }

    func testDriftMakesItWorseButNotHopeless() throws {
        let gentle = try measure("Brooklyn, 5 m drift", south: 40.665, north: 40.690,
                                 west: -73.995, east: -73.965, drift: 5, walks: 15)
        let rough = try measure("Brooklyn, 30 m drift", south: 40.665, north: 40.690,
                                west: -73.995, east: -73.965, drift: 30, walks: 15)
        XCTAssertGreaterThan(gentle, rough, "less drift should match better")
        XCTAssertGreaterThan(rough, 0.5, "and bad drift should still be better than a guess")
    }
}

extension Wobble {
    mutating func unit() -> Double { nudge(1).north / 2 + 0.5 }
}

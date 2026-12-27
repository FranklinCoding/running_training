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
    ///
    /// The error is the error that is asked for, and it behaves like GPS
    /// error rather than like dice.
    ///
    /// The first version of this called `nudge(drift / 2)`, and the sum of
    /// four uniforms has a deviation of a third, so "22 metres of drift"
    /// was in fact about three and a half metres per axis — eight metres of
    /// total error where the label said twenty-two. It was also independent
    /// at every fix, which averages out over a few seconds and is the
    /// easiest thing in the world to match, and every fix carried a perfect
    /// heading, which no phone has ever produced. The scores it printed
    /// were of a problem nobody has.
    ///
    /// Now: a first-order process with a sixty-second memory, so the error
    /// sits off to one side for most of a block and then wanders back,
    /// which is what sends a matcher onto the next street over; headings
    /// with fifteen degrees of noise on them; and one fix in six with no
    /// heading at all, as happens when you slow down at a corner.
    /// What the confidence is worth as a filter: of the stretches it
    /// calls sure, how many were on a street that was really walked, and
    /// how much true walking the doubtful ones hold back.
    private func reportConfidence(_ name: String,
                                  _ all: [(sure: Double, right: Bool, metres: Double)]) {
        guard !all.isEmpty else { return }
        var line = "CONFIDENCE \(name):"
        for bar in [0.5, 0.6, 0.72, 0.8, 0.9] {
            let bright = all.filter { $0.sure >= bar }
            let metres = bright.reduce(0) { $0 + $1.metres }
            let right = bright.filter(\.right).reduce(0) { $0 + $1.metres }
            let share = metres > 0 ? right / metres * 100 : 0
            line += String(format: " | >=%.2f: %.0f%% right of %.0f m", bar, share, metres)
        }
        print(line)
        let sorted = all.map(\.sure).sorted()
        func at(_ q: Double) -> Double {
            sorted[min(sorted.count - 1, Int(Double(sorted.count) * q))]
        }
        print(String(format: "CONFIDENCE %@ spread: 10%% %.2f, 50%% %.2f, 90%% %.2f, of %d stretches",
                     name, at(0.1), at(0.5), at(0.9), sorted.count))
    }

    private func fixes(along route: [Int32], in network: StreetNetwork,
                       drift: Double, seed: UInt64) -> [LocationSample] {
        var generator = Wobble(seed: seed &+ 99)
        // Three seconds a fix, sixty seconds of memory.
        let memory = exp(-3.0 / 60.0)
        let fresh = drift * (1 - memory * memory).squareRoot()
        var errorNorth = generator.gaussian() * drift
        var errorEast = generator.gaussian() * drift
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
                    errorNorth = errorNorth * memory + generator.gaussian() * fresh
                    errorEast = errorEast * memory + generator.gaussian() * fresh
                    let drifted = offset(exact, north: errorNorth, east: errorEast)
                    var bearing = atan2((b.longitude - a.longitude) * cos(a.latitude * .pi / 180),
                                        b.latitude - a.latitude) * 180 / .pi
                    bearing += generator.gaussian() * 15
                    if bearing < 0 { bearing += 360 }
                    if bearing >= 360 { bearing -= 360 }
                    // One fix in six has no heading, the way a phone reports
                    // none when you slow to a walk at a corner.
                    let known = generator.unit() > 1.0 / 6.0
                    samples.append(LocationSample(
                        timestamp: time, latitude: drifted.latitude, longitude: drifted.longitude,
                        horizontalAccuracy: max(5, drift),
                        speed: known ? 1.35 : 0.4, course: known ? bearing : -1))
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
        var walkedMetres = 0.0
        var foundMetres = 0.0
        var missedWhole = 0.0, missedPart = 0.0
        var missedWholeCount = 0, missedPartCount = 0
        var walksMeasured = 0
        /// Every stretch the matcher produced: how sure it was, whether it
        /// was right, and how long it was. What the report is for is
        /// deciding where to put the line between "light this street" and
        /// "show a haze", and that cannot be done without seeing both
        /// sides of it.
        var confidences: [(sure: Double, right: Bool, metres: Double)] = []

        for (number, start) in starts.prefix(walks * 3).enumerated() {
            guard walksMeasured < walks else { break }
            let truth = route(from: start, metres: 500, in: network, seed: UInt64(number) &+ 1)
            guard truth.count >= 3 else { continue }
            let truthStreets = Set(truth.map { street($0, network) })
            // How far the walk really went, folded onto its streets the
            // same way the match is folded onto them — the stretch of each
            // street that was actually covered, not the whole street.
            //
            // Counting the whole street was why the first version of this
            // said eighteen per cent of Brooklyn was missing: a route that
            // turns the corner halfway down a block was credited with the
            // whole block, so the match could not reach it however right
            // it was. Five of the streets it called "never found" were
            // streets the walk had barely entered.
            var truthWalk = ExploredNetwork(network: network)
            truthWalk.add([MapMatcher.Leg(runs: truth.map {
                MapMatcher.Run(edge: $0, from: 0, to: network.edges[Int($0)].length)
            }, openGround: [], started: 0, ended: 0, confidence: 1)])
            var truthLengths: [Int32: Double] = [:]
            for (edge, intervals) in truthWalk.walkedStretches() {
                truthLengths[edge] = intervals.reduce(0) { $0 + ($1.to - $1.from) }
            }
            let trueLength = truthLengths.values.reduce(0, +)
            walkedMetres += trueLength
            var foundOnStreet: [Int32: Double] = [:]

            let samples = fixes(along: truth, in: network, drift: drift, seed: UInt64(number))
            guard samples.count >= 10 else { continue }
            walksMeasured += 1

            // Measured on what the map draws, not on the raw runs. A walk
            // down one side of a street produces runs on the sidewalk, on
            // the crossings and sometimes on the roadway, and adding those
            // up counts one street three times — which made the first
            // version of this report nine kilometres matched for three
            // kilometres walked. Folded onto the streets they belong to,
            // the two are comparable.
            let legs = matcher.match(samples)
            for leg in legs {
                for run in leg.runs {
                    let metres = abs(run.to - run.from)
                    guard metres > 0.5 else { continue }
                    confidences.append((run.confidence,
                                        truthStreets.contains(run.edge), metres))
                }
            }
            var explored = ExploredNetwork(network: network)
            explored.add(legs)
            for (edge, intervals) in explored.walkedStretches() {
                let metres = intervals.reduce(0) { $0 + ($1.to - $1.from) }
                allMetres += metres
                if truthStreets.contains(edge) {
                    rightMetres += metres
                    foundOnStreet[edge, default: 0] += metres
                }
            }
            // Open ground is not wrong, but it is not right either: a walk
            // down a street that came back as a field has failed, so it
            // counts against the score.
            for leg in legs {
                for ground in leg.openGround {
                    for step in 1..<max(2, ground.count) {
                        allMetres += StreetNetwork.metres(ground[step - 1], ground[step])
                    }
                }
            }
            // Never more of a street than the street has.
            for (edge, metres) in foundOnStreet {
                foundMetres += min(metres, truthLengths[edge] ?? metres)
            }
            // Where the missing route went: whole streets the matcher
            // never put the walk on, against streets it found but did not
            // cover end to end. The two want different fixes, and until
            // this was counted it was not obvious which one 18% was.
            for (parent, length) in truthLengths {
                let got = foundOnStreet[parent] ?? 0
                if got <= 0.5 {
                    missedWhole += length
                    missedWholeCount += 1
                } else if got < length - 1 {
                    missedPart += length - got
                    missedPartCount += 1
                }
            }
        }

        print("  cuts inside walks: \(MapMatcher.cuts), of which joined up: \(MapMatcher.bridged)")
        MapMatcher.cuts = 0; MapMatcher.bridged = 0
        if missedWhole + missedPart > 0 {
            print(String(format: "  missing: %.0f m on %d streets never found, "
                         + "%.0f m on %d streets found but not covered end to end",
                         missedWhole, missedWholeCount, missedPart, missedPartCount))
        }
        let score = allMetres > 0 ? rightMetres / allMetres : 0
        let found = walkedMetres > 0 ? foundMetres / walkedMetres : 0
        reportConfidence(name, confidences)
        print(String(format: "ACCURACY %@: %.1f%% of the match on the right street, "
                     + "%.1f%% of the route walked found "
                     + "(%d walks, %.0f m of drift, %.0f m matched of %.0f m walked)",
                     label as NSString, score * 100, found * 100,
                     walksMeasured, drift, allMetres, walkedMetres))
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
        XCTAssertGreaterThan(score, 0.5,
                             "Midtown should still be better than a coin toss")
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

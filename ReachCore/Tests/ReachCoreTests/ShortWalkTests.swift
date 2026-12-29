import XCTest
@testable import ReachCore

/// Short walks with shop stops in them — the case the field report showed
/// coming out as disconnected pieces on the map.
///
/// One cause is certain, because it is visible in the code and reproduced
/// here: fixes taken while resting were thrown away, so a stop of three or
/// four minutes left a hole longer than the tracer's two-minute limit, and
/// one walk became two pieces with a stray cluster between them. Whether
/// anything else also contributes is not established — no data from the
/// phone has been looked at — so the matcher has its own rules for the two
/// other ways this picture can arise, and its own tests.
///
/// These tests measure how much of such a walk survives, with the stop
/// bridged and without.
final class ShortWalkTests: XCTestCase {
    private func network() throws -> StreetNetwork { try BundledNetwork.required() }

    /// A walk of a few blocks with stops in it, as fixes.
    private struct Trip {
        var truth: [GeoCoordinate]
        var samples: [LocationSample]
        /// The fixes a version that discards resting fixes would keep.
        var withoutBridging: [LocationSample]
    }

    private func isRoadway(_ edge: Int32, _ network: StreetNetwork) -> Bool {
        let e = network.edges[Int(edge)]
        return e.parent < 0 || e.parent == edge
    }

    /// Walks `blocks` blocks from a seed, stopping for `stop` seconds
    /// every `every` blocks.
    private func trip(near seed: GeoCoordinate, blocks: Int, stop: Double,
                      every: Int, in network: StreetNetwork,
                      seed random: UInt64) throws -> Trip {
        var run: [Int32] = []
        let start = try XCTUnwrap(network.edges(near: seed, radius: 300).sorted()
            .first { isRoadway($0, network) && network.name(of: $0) != nil })
        run.append(start)
        var node = network.edges[Int(start)].to
        while run.count < blocks {
            let next = network.outgoing(node).sorted().first {
                isRoadway($0, network) && !run.contains($0) && network.name(of: $0) != nil
            }
            guard let next else { break }
            run.append(next)
            let e = network.edges[Int(next)]
            node = e.from == node ? e.to : e.from
        }
        guard run.count >= 2 else { throw XCTSkip("no walkable run near the seed") }

        var path: [GeoCoordinate] = []
        for edge in run {
            for point in network.points(of: edge) where path.last != point { path.append(point) }
        }
        let dense = Scenarios.densify(path, everyMetres: 8)
        guard dense.count > 8 else { throw XCTSkip("run too short") }

        var generator = SplitMix64(seed: random)
        var samples: [LocationSample] = []
        var kept: [LocationSample] = []
        var time = 1_700_000_000.0
        let wobble = 9.0 / StreetNetwork.metresPerDegree
        // Stops land every `every` blocks, by position along the walk.
        let stride = max(1, dense.count / max(1, blocks / max(1, every)))

        for (index, point) in dense.enumerated() {
            if index > 0 { time += Geo.distance(dense[index - 1], point) / 1.35 }
            func fix(_ at: Double, _ where_: GeoCoordinate, _ accuracy: Double) -> LocationSample {
                LocationSample(timestamp: at,
                               latitude: where_.latitude
                                + generator.nextDouble(in: -0.5...0.5) * wobble,
                               longitude: where_.longitude
                                + generator.nextDouble(in: -0.5...0.5) * wobble,
                               horizontalAccuracy: accuracy, speed: 1.35, course: -1)
            }
            let walking = fix(time, point, 9)
            samples.append(walking)
            kept.append(walking)

            // A shop stop: the phone sits there, fixes keep arriving at
            // reduced accuracy, and the old build threw them all away.
            if index > 0, index % stride == 0, index < dense.count - 2 {
                var waited = 0.0
                while waited < stop {
                    waited += 20
                    time += 20
                    // Indoors: coarser, and wandering a little.
                    samples.append(fix(time, point, 22))
                }
            }
        }
        return Trip(truth: dense, samples: samples, withoutBridging: kept)
    }

    /// The share of the true walk that ends up lit.
    /// What the map shows against what was walked, both ways round.
    ///
    /// Recovery alone is the flattering half of the question: a matcher
    /// that lit every street in the borough would score 100%. Bridging
    /// writes real fixes across a stop, so the risk it carries is the
    /// other half — a corner cut across a block, or indoor wander matched
    /// onto a side street nobody walked down. `strayMetres` is the length
    /// drawn that is nowhere near the true route, and it is the number
    /// that has to stay at zero.
    private struct Verdict {
        var recovered: Double
        var missedMetres: Double
        var strayMetres: Double
        var drawnMetres: Double
    }

    private func compare(_ samples: [LocationSample], truth: [GeoCoordinate],
                         network: StreetNetwork) -> Verdict {
        let truthThick = Scenarios.densify(truth, everyMetres: 8)
        let matcher = MapMatcher(network: network)
        var explored = ExploredNetwork(network: network)
        explored.add(matcher.match(samples))

        // Each lit stretch is measured on its own. Stringing them into one
        // polyline, as a first version of this did, invents a segment
        // between every pair of unrelated edges and makes the answer depend
        // on the order a dictionary happened to yield them in: three runs
        // of the same seeded trips gave 0 m, 308 m and 488 m wrongly lit.
        // The stretches are a set, not a path, and are counted as one.
        let stretches = explored.walkedStretches()
            .filter { !$0.1.isEmpty }
            .map { $0.0 }
            .sorted()

        var drawnPoints: [GeoCoordinate] = []
        var stray = 0.0, drawnLength = 0.0
        for edge in stretches {
            let points = network.points(of: edge)
            guard points.count > 1 else { continue }
            drawnPoints.append(contentsOf: Scenarios.densify(points, everyMetres: 8))
            for (a, b) in zip(points, points.dropFirst()) {
                let piece = Geo.distance(a, b)
                guard piece > 0 else { continue }
                drawnLength += piece
                if (truthThick.map { Geo.distance($0, middleOf(a, b)) }.min() ?? .infinity) > 25 {
                    stray += piece
                }
            }
        }

        var covered = 0.0, total = 0.0
        for (a, b) in zip(truth, truth.dropFirst()) {
            let piece = Geo.distance(a, b)
            guard piece > 0 else { continue }
            total += piece
            if (drawnPoints.map { Geo.distance($0, middleOf(a, b)) }.min() ?? .infinity) <= 25 {
                covered += piece
            }
        }
        return Verdict(recovered: total > 0 ? covered / total : 0,
                       missedMetres: total - covered,
                       strayMetres: stray,
                       drawnMetres: drawnLength)
    }

    private func middleOf(_ a: GeoCoordinate, _ b: GeoCoordinate) -> GeoCoordinate {
        GeoCoordinate(latitude: (a.latitude + b.latitude) / 2,
                      longitude: (a.longitude + b.longitude) / 2)
    }

    private func recovered(_ samples: [LocationSample], truth: [GeoCoordinate],
                           network: StreetNetwork) -> Double {
        compare(samples, truth: truth, network: network).recovered
    }

    /// How many separate pieces the walk comes out as.
    private func pieces(_ samples: [LocationSample], network: StreetNetwork) -> Int {
        MapMatcher(network: network).match(samples).count
    }

    func testShortWalksWithShopStops() throws {
        let network = try network()
        let places: [(String, GeoCoordinate)] = [
            ("Brooklyn", GeoCoordinate(latitude: 40.6815, longitude: -73.9771)),
            ("Manhattan", GeoCoordinate(latitude: 40.7549, longitude: -73.9840)),
            ("Queens", GeoCoordinate(latitude: 40.7596, longitude: -73.8300)),
        ]
        var withBridge: [Double] = [], without: [Double] = []
        var piecesWith = 0, piecesWithout = 0, trips = 0
        var missed = 0.0, missedWithout = 0.0
        var strayed = 0.0, strayedWithout = 0.0, drawn = 0.0

        for (place, at) in places {
            for blocks in [2, 3, 4] {
                for stop in [180.0, 300.0] {
                    guard let made = try? trip(near: at, blocks: blocks, stop: stop,
                                               every: 1, in: network,
                                               seed: UInt64(blocks) &* 31 &+ UInt64(stop))
                    else { continue }
                    trips += 1
                    // Everything recorded, with the stops bridged sparsely.
                    let bridged = Self.bridge(made.samples)
                    let withIt = compare(bridged, truth: made.truth, network: network)
                    let withoutIt = compare(made.withoutBridging, truth: made.truth,
                                            network: network)
                    let a = withIt.recovered, b = withoutIt.recovered
                    withBridge.append(a)
                    without.append(b)
                    missed += withIt.missedMetres
                    missedWithout += withoutIt.missedMetres
                    strayed += withIt.strayMetres
                    strayedWithout += withoutIt.strayMetres
                    drawn += withIt.drawnMetres
                    piecesWith += pieces(bridged, network: network)
                    piecesWithout += pieces(made.withoutBridging, network: network)
                    print(String(format: "SHORT %@ %d blocks, %.0f s stops: "
                                 + "%.0f%% recovered bridged, %.0f%% without",
                                 place, blocks, stop, a * 100, b * 100))
                }
            }
        }

        guard trips > 0 else { throw XCTSkip("no trips could be built") }
        let bridgedAverage = withBridge.reduce(0, +) / Double(withBridge.count) * 100
        let withoutAverage = without.reduce(0, +) / Double(without.count) * 100
        print(String(format: "SHORT totals: %d trips, %.1f%% recovered with bridging, "
                     + "%.1f%% without; %d pieces with, %d without",
                     trips, bridgedAverage, withoutAverage, piecesWith, piecesWithout))
        print(String(format: "SHORT missed %.0f m with bridging, %.0f m without; "
                     + "wrongly lit %.0f m of %.0f m drawn (%.2f%%), %.0f m without",
                     missed, missedWithout, strayed, drawn,
                     drawn > 0 ? strayed / drawn * 100 : 0, strayedWithout))
        XCTAssertGreaterThanOrEqual(bridgedAverage, withoutAverage - 1,
                                    "bridging must not lose ground")
        XCTAssertLessThanOrEqual(piecesWith, piecesWithout,
                                 "and it must not leave the walk in more pieces")

        // The point of the exercise. Joining pieces across a stop is only
        // worth doing if it never claims a street nobody walked down, so
        // bridging may not light one metre more of wrong street than
        // recording without it already does.
        XCTAssertLessThanOrEqual(strayed, strayedWithout + 1,
                                 "bridging must not light streets that were not walked")
    }

    /// The same rule the recorder uses: one fix per half minute from a
    /// rest, and only the accurate ones.
    /// The same rule the recorder uses, so the measurement is of the
    /// shipped behaviour and not of an idealised version of it.
    static func bridge(_ samples: [LocationSample], spread: Double = 25) -> [LocationSample] {
        var result: [LocationSample] = []
        var resting: [LocationSample] = []

        func flush() {
            defer { resting.removeAll() }
            guard !resting.isEmpty else { return }
            let anchor = Self.anchor(of: resting)
            var last: Double?
            for sample in resting {
                guard sample.horizontalAccuracy > 0, sample.horizontalAccuracy <= 30 else { continue }
                guard Geo.distance(sample.coordinate, anchor) <= spread else { continue }
                if let last, sample.timestamp - last < 30 { continue }
                last = sample.timestamp
                result.append(sample)
            }
        }

        for sample in samples {
            if sample.horizontalAccuracy <= 15 {
                flush()
                result.append(sample)
            } else {
                resting.append(sample)
            }
        }
        flush()
        return result.sorted { $0.timestamp < $1.timestamp }
    }

    /// Where a rest actually was: the middle value in each direction, which
    /// a handful of wild indoor fixes cannot drag away from the truth.
    static func anchor(of samples: [LocationSample]) -> GeoCoordinate {
        let lat = samples.map(\.latitude).sorted()
        let lon = samples.map(\.longitude).sorted()
        return GeoCoordinate(latitude: lat[lat.count / 2], longitude: lon[lon.count / 2])
    }

    /// A walk back down the same avenue right after a ride. The ride must
    /// not be drawn, and the walk must be.
    func testAWalkBackDownTheSameAvenueAfterARide() throws {
        let network = try network()
        let seed = GeoCoordinate(latitude: 40.7549, longitude: -73.9840)
        let edge = try XCTUnwrap(network.edges(near: seed, radius: 200).sorted()
            .first { isRoadway($0, network) && network.name(of: $0) != nil })
        let points = Scenarios.densify(network.points(of: edge), everyMetres: 8)
        guard points.count > 4 else { throw XCTSkip("street too short") }

        var samples: [LocationSample] = []
        var time = 1_700_000_000.0
        for (index, point) in points.enumerated() {
            if index > 0 { time += Geo.distance(points[index - 1], point) / 11 }
            samples.append(LocationSample(timestamp: time, latitude: point.latitude,
                                          longitude: point.longitude,
                                          horizontalAccuracy: 9, speed: 11, course: -1))
        }
        let rideEnded = time
        time += 120
        for (index, point) in points.reversed().enumerated() {
            if index > 0 { time += 8 / 1.35 }
            samples.append(LocationSample(timestamp: time, latitude: point.latitude,
                                          longitude: point.longitude,
                                          horizontalAccuracy: 9, speed: 1.35, course: -1))
        }
        let spells = [
            GapWitness.Spell(kind: .automotive, start: 1_700_000_000,
                             seconds: rideEnded - 1_700_000_000 + 1),
            GapWitness.Spell(kind: .walking, start: rideEnded + 110,
                             seconds: time - rideEnded - 100),
        ]
        let kept = TravelJudge().walks(in: samples, spells: spells).flatMap { $0 }
        XCTAssertFalse(kept.isEmpty, "the walk back is kept")
        XCTAssertTrue(kept.allSatisfy { $0.timestamp > rideEnded },
                      "and none of the ride is")
        let share = recovered(kept, truth: points, network: network)
        print(String(format: "SHORT walk back after a ride: %.0f%% recovered", share * 100))
        XCTAssertGreaterThan(share, 0.7, "the avenue is lit by the walk back")
    }
}

import XCTest
@testable import ReachCore

/// A fresh trial of the gap filling, on walks and places the rules were
/// not tuned against.
///
/// The 147 cuts in `RouteGuesserTests` were used to find the rules, so
/// they cannot also be used to judge them: every fix made there was made
/// knowing what those cuts contained. These are new seeds in all five
/// boroughs, with shapes chosen to be awkward — straight runs, single
/// turns, detours, loops and parallel avenues.
final class GapFillingFieldTests: XCTestCase {
    private func network() throws -> StreetNetwork { try BundledNetwork.required() }

    /// The middle of each borough, by a public landmark.
    private static let places: [(borough: String, at: GeoCoordinate)] = [
        ("Manhattan", GeoCoordinate(latitude: 40.7580, longitude: -73.9855)),
        ("Brooklyn", GeoCoordinate(latitude: 40.6826, longitude: -73.9754)),
        ("Queens", GeoCoordinate(latitude: 40.7596, longitude: -73.8300)),
        ("Bronx", GeoCoordinate(latitude: 40.8296, longitude: -73.9262)),
        ("Staten Island", GeoCoordinate(latitude: 40.6437, longitude: -74.0765)),
    ]

    enum Shape: String, CaseIterable {
        case straight, oneTurn, detour, loop, parallelAvenues

        /// Whether the walk ever turns off the street it started on. The
        /// two are worth reporting apart: a straight run is the case the
        /// guessing should be best at.
        var turns: Bool { self != .straight }
    }

    private func isRoadway(_ edge: Int32, _ network: StreetNetwork) -> Bool {
        let e = network.edges[Int(edge)]
        return e.parent < 0 || e.parent == edge
    }

    /// Builds a walk of the given shape on the real network.
    private func route(_ shape: Shape, near seed: GeoCoordinate, blocks: Int,
                       in network: StreetNetwork, random: inout SplitMix64) -> [Int32]? {
        // Sorted, because the lookup does not promise an order and an
        // unordered start means a different set of walks every run — and
        // then the counts reported from this trial are not the same twice
        // and cannot be quoted.
        let nearby = network.edges(near: seed, radius: 400).filter {
            isRoadway($0, network) && network.name(of: $0) != nil
        }.sorted()
        guard !nearby.isEmpty else { return nil }
        let startAt = Int(random.nextDouble(in: 0...Double(nearby.count - 1)).rounded())
        let first = nearby[min(startAt, nearby.count - 1)]

        var run = [first]
        var node = network.edges[Int(first)].to
        var street = network.street(of: first)
        var turnsLeft: Int
        switch shape {
        case .straight: turnsLeft = 0
        case .oneTurn: turnsLeft = 1
        case .detour: turnsLeft = 3
        case .loop: turnsLeft = 3
        case .parallelAvenues: turnsLeft = 2
        }

        var sinceTurn = 0
        while run.count < blocks {
            let out = network.outgoing(node).filter {
                isRoadway($0, network) && !run.contains($0) && network.name(of: $0) != nil
            }.sorted()
            guard !out.isEmpty else { break }
            // Carry on along the same street where possible.
            let ahead = out.filter { network.street(of: $0) == street }
            let turning = out.filter { network.street(of: $0) != street }
            var next: Int32
            let wantsTurn = turnsLeft > 0 && sinceTurn >= max(1, blocks / (turnsLeft + 1))
            if wantsTurn, !turning.isEmpty {
                let pick = Int(random.nextDouble(in: 0...Double(turning.count - 1)).rounded())
                next = turning[min(pick, turning.count - 1)]
                turnsLeft -= 1
                sinceTurn = 0
                street = network.street(of: next)
            } else if let straightOn = ahead.first {
                next = straightOn
                sinceTurn += 1
            } else if !turning.isEmpty {
                let pick = Int(random.nextDouble(in: 0...Double(turning.count - 1)).rounded())
                next = turning[min(pick, turning.count - 1)]
                street = network.street(of: next)
                sinceTurn = 0
            } else {
                break
            }
            run.append(next)
            let e = network.edges[Int(next)]
            node = e.from == node ? e.to : e.from
        }
        return run.count >= max(4, blocks / 2) ? run : nil
    }

    /// Fixes along a route, at a walking pace, with ordinary drift.
    private func walk(_ edges: [Int32], in network: StreetNetwork,
                      random: inout SplitMix64) -> (truth: [GeoCoordinate],
                                                    samples: [LocationSample])? {
        var path: [GeoCoordinate] = []
        for edge in edges {
            for point in network.points(of: edge) where path.last != point { path.append(point) }
        }
        guard path.count > 4 else { return nil }
        let dense = Scenarios.densify(path, everyMetres: 8)
        var time = 1_700_000_000.0
        var samples: [LocationSample] = []
        let wobble = 9.0 / StreetNetwork.metresPerDegree
        for (index, point) in dense.enumerated() {
            if index > 0 { time += Geo.distance(dense[index - 1], point) / 1.35 }
            samples.append(LocationSample(
                timestamp: time,
                latitude: point.latitude + random.nextDouble(in: -0.5...0.5) * wobble,
                longitude: point.longitude + random.nextDouble(in: -0.5...0.5) * wobble,
                horizontalAccuracy: 9, speed: 1.35, course: -1))
        }
        return (dense, samples)
    }

    /// The share of the guessed line lying on the ground actually walked.
    private func onTheRightStreet(_ route: [Int32], truth: [GeoCoordinate],
                                  network: StreetNetwork) -> Double {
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
                if (truth.map { Geo.distance($0, middle) }.min() ?? .infinity) <= 25 {
                    right += piece
                }
            }
        }
        return total > 0 ? right / total : 0
    }

    /// The share of the walk the guessed line actually covers. A route can
    /// be entirely on the right streets and still be half the journey.
    private func coverageOfTruth(_ route: [Int32], truth: [GeoCoordinate],
                                 network: StreetNetwork) -> Double {
        var drawn: [GeoCoordinate] = []
        for edge in route {
            for point in network.points(of: edge) where drawn.last != point { drawn.append(point) }
        }
        guard drawn.count > 1, truth.count > 1 else { return 0 }
        // The guessed line has vertices only where the network has them,
        // which on a long straight block means just the two ends. Measured
        // against those, the middle of the block looks uncovered when it
        // is drawn straight through. Filling it in at the same spacing as
        // the truth makes the two comparable.
        drawn = Scenarios.densify(drawn, everyMetres: 8)
        var covered = 0.0, total = 0.0
        for (a, b) in zip(truth, truth.dropFirst()) {
            let piece = Geo.distance(a, b)
            guard piece > 0 else { continue }
            total += piece
            let middle = GeoCoordinate(latitude: (a.latitude + b.latitude) / 2,
                                       longitude: (a.longitude + b.longitude) / 2)
            if (drawn.map { Geo.distance($0, middle) }.min() ?? .infinity) <= 25 {
                covered += piece
            }
        }
        return total > 0 ? covered / total : 0
    }

    private struct Result {
        var filled = 0, unsure = 0, left = 0
        var correct = 0
        var accuracies: [Double] = []
        var coverages: [Double] = []
    }

    func testTheRuleOnFreshGround() throws {
        let network = try network()
        let guesser = RouteGuesser(network: network)
        var byShape: [Shape: Result] = [:]
        var reasons: [String: Int] = [:]
        var straight = Result(), turning = Result()

        // Seeds never used to tune anything.
        for seed in stride(from: UInt64(0x5EED_0001), to: UInt64(0x5EED_0019), by: 1) {
            var random = SplitMix64(seed: seed)
            for (_, place) in Self.places {
                for shape in Shape.allCases {
                    for blocks in [4, 7, 11] {
                        guard let edges = route(shape, near: place, blocks: blocks,
                                                in: network, random: &random),
                              let made = walk(edges, in: network, random: &random),
                              made.samples.count > 16 else { continue }
                        let samples = made.samples
                        let a = samples.count / 6
                        let b = samples.count - samples.count / 6
                        guard b > a + 4 else { continue }

                        var metres = 0.0
                        for i in a..<b { metres += Geo.distance(made.truth[i], made.truth[i + 1]) }
                        guard metres > 120 else { continue }
                        let cutTruth = Array(made.truth[a...b])

                        let gap = Gap(before: samples[a], after: samples[b])
                        // A real pedometer is a few per cent out.
                        let measured = metres * random.nextDouble(in: 0.97...1.04)
                        let witness = GapWitness(
                            start: gap.start, end: gap.end,
                            steps: Int(measured * 1.38), metres: measured,
                            spells: [.init(kind: .walking, start: gap.start,
                                           seconds: gap.seconds)])
                        let guess = guesser.guess(gap, witness: witness)
                        reasons[guess.reason.replacingOccurrences(
                            of: "[0-9]+", with: "N", options: .regularExpression),
                            default: 0] += 1

                        var result = byShape[shape] ?? Result()
                        switch guess.verdict {
                        case .left:
                            result.left += 1
                            if shape.turns { turning.left += 1 } else { straight.left += 1 }
                        case .unsure:
                            result.unsure += 1
                            if shape.turns { turning.unsure += 1 } else { straight.unsure += 1 }
                        case .filled:
                            result.filled += 1
                            let onStreet = onTheRightStreet(guess.routes[0], truth: cutTruth,
                                                            network: network)
                            let covers = coverageOfTruth(guess.routes[0], truth: cutTruth,
                                                         network: network)
                            result.accuracies.append(onStreet)
                            result.coverages.append(covers)
                            // Correct means almost all of it on the right
                            // street, not merely most of it.
                            if onStreet >= 0.95 { result.correct += 1 }
                            if shape.turns {
                                turning.filled += 1
                                turning.accuracies.append(onStreet)
                                turning.coverages.append(covers)
                                if onStreet >= 0.95 { turning.correct += 1 }
                            } else {
                                straight.filled += 1
                                straight.accuracies.append(onStreet)
                                straight.coverages.append(covers)
                                if onStreet >= 0.95 { straight.correct += 1 }
                            }
                        }
                        byShape[shape] = result
                    }
                }
            }
        }

        func report(_ name: String, _ r: Result) {
            let cuts = r.filled + r.unsure + r.left
            guard cuts > 0 else { return }
            var line = "FIELD \(name): \(cuts) cuts, \(r.filled) filled, "
                + "\(r.unsure) unsure, \(r.left) left alone"
            if r.filled > 0 {
                let share = Double(r.correct) / Double(r.filled) * 100
                let onStreet = r.accuracies.reduce(0, +) / Double(r.accuracies.count) * 100
                let covers = r.coverages.reduce(0, +) / Double(r.coverages.count) * 100
                line += String(format: " | %d/%d correct at 95%% (%.1f%%), "
                               + "%.1f%% on street, %.1f%% of the walk covered",
                               r.correct, r.filled, share, onStreet, covers)
            }
            print(line)
        }

        for shape in Shape.allCases { report(shape.rawValue, byShape[shape] ?? Result()) }
        report("STRAIGHT", straight)
        report("TURNING", turning)
        var all = Result()
        for r in byShape.values {
            all.filled += r.filled; all.unsure += r.unsure; all.left += r.left
            all.correct += r.correct
            all.accuracies += r.accuracies; all.coverages += r.coverages
        }
        report("ALL", all)
        for (reason, count) in reasons.sorted(by: { $0.value > $1.value }) {
            print("FIELD why: \(count) × \(reason)")
        }
        let share = all.filled > 0 ? Double(all.correct) / Double(all.filled) : 0
        print(String(format: "FIELD gate: %d filled, %.1f%% correct — drawing %@",
                     all.filled, share * 100,
                     (all.filled >= 100 && share >= 0.95) ? "ALLOWED" : "REFUSED"))
        XCTAssertGreaterThan(all.filled + all.unsure + all.left, 400,
                             "the trial has to be big enough to mean something")
    }
}

/// A verdict about somebody's walk must not depend on how a hash table
/// felt that morning.
final class GuessDeterminismTests: XCTestCase {
    func testTheSameGapIsJudgedTheSameWayTwice() throws {
        let network = try BundledNetwork.required()
        let guesser = RouteGuesser(network: network)
        let seed = GeoCoordinate(latitude: 40.7580, longitude: -73.9855)
        // Two fixes a few blocks apart in Midtown.
        let a = LocationSample(timestamp: 1_000, latitude: seed.latitude,
                               longitude: seed.longitude,
                               horizontalAccuracy: 9, speed: 1.35, course: -1)
        let b = LocationSample(timestamp: 1_300, latitude: seed.latitude + 0.0035,
                               longitude: seed.longitude - 0.0012,
                               horizontalAccuracy: 9, speed: 1.35, course: -1)
        let gap = Gap(before: a, after: b)
        let witness = GapWitness(start: gap.start, end: gap.end, steps: 560, metres: 405,
                                 spells: [.init(kind: .walking, start: gap.start,
                                                seconds: gap.seconds)])

        let first = guesser.guess(gap, witness: witness)
        for _ in 0..<6 {
            let again = guesser.guess(gap, witness: witness)
            XCTAssertEqual(again.verdict, first.verdict, "the verdict must not wander")
            XCTAssertEqual(again.reason, first.reason)
            XCTAssertEqual(again.routes.first ?? [], first.routes.first ?? [],
                           "and nor must the route it chose")
        }
    }
}

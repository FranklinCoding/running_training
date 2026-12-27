// Test-data generation. Debug builds only: App Review guideline 2.3.1 forbids
// hidden features, so none of this may exist in a Release binary. `swift test`
// builds in debug, so the tests still see it.
#if DEBUG
import Foundation

/// The hard cases, laid out on the real network on purpose.
///
/// Each of these is a thing that breaks a naive snapper, and each is here
/// because the answer is known: we build the route off the network, so the
/// streets it ought to come back as are the streets it was made from. That
/// is what lets a test say "99.1% on the right street" rather than "it drew
/// something".
public enum Scenarios {
    /// What a scenario is made of: the clean route a person walked, the
    /// fixes a phone would have recorded, and the edges the answer should
    /// be.
    public struct Case: Sendable {
        public var name: String
        /// The route as walked, with no error on it.
        public var truth: [GeoCoordinate]
        /// What the phone recorded: the truth with GPS error put back.
        public var recorded: [GeoCoordinate]
        /// The network edges the route was built from, where there are any.
        /// A lawn crossing has none, and that is the point of it.
        public var edges: [Int32]
        /// Seconds between fixes. A subway ride is a long gap.
        public var gaps: [Int]
        public var metresOfDrift: Double

        public func samples(from start: Date) -> [LocationSample] {
            var time = start.timeIntervalSince1970
            var result: [LocationSample] = []
            for (index, point) in recorded.enumerated() {
                if index > 0 { time += Double(index - 1 < gaps.count ? gaps[index - 1] : 3) }
                result.append(LocationSample(
                    timestamp: time,
                    latitude: point.latitude,
                    longitude: point.longitude,
                    horizontalAccuracy: max(5, metresOfDrift),
                    speed: 1.4,
                    course: -1))
            }
            return result
        }
    }

    // Places the cases are built around. Public landmarks, nothing personal.
    public static let bergenStreet = GeoCoordinate(latitude: 40.6815, longitude: -73.9771)
    static let prospectPark = GeoCoordinate(latitude: 40.6602, longitude: -73.9690)
    static let longMeadow = GeoCoordinate(latitude: 40.6646, longitude: -73.9721)
    static let brooklynBridge = GeoCoordinate(latitude: 40.7061, longitude: -73.9969)
    static let midtown = GeoCoordinate(latitude: 40.7549, longitude: -73.9840)
    static let unionSquare = GeoCoordinate(latitude: 40.7359, longitude: -73.9911)
    static let timesSquare = GeoCoordinate(latitude: 40.7580, longitude: -73.9855)

    /// Every case, in the order they are worth reading.
    public static func all(network: StreetNetwork,
                           seed: UInt64 = 0xB0DE_6A00) -> [Case] {
        [
            roundTheBlock(network: network, seed: seed),
            parkPath(network: network, seed: seed &+ 1),
            acrossTheLawn(network: network, seed: seed &+ 2),
            overTheBridge(network: network, seed: seed &+ 3),
            twoParallelStreets(network: network, seed: seed &+ 4),
            midtownDrift(network: network, seed: seed &+ 5),
            subwayGap(network: network, seed: seed &+ 6)
        ].compactMap { $0 }
    }

    /// All the way round one block, which should fill the whole of it in.
    public static func roundTheBlock(network: StreetNetwork, seed: UInt64) -> Case? {
        let router = NetworkRouter(network: network, seed: seed)
        let ring = router.circuit(near: bergenStreet)
        guard ring.count > 3 else { return nil }
        let dense = densify(ring, everyMetres: 10)
        return Case(name: "Round the block",
                    truth: dense,
                    recorded: NetworkRouter.drifted(dense, metres: 7, seed: seed),
                    edges: [], gaps: [], metresOfDrift: 7)
    }

    /// A path through a park, which is not a street and is narrower.
    public static func parkPath(network: StreetNetwork, seed: UInt64) -> Case? {
        var router = NetworkRouter(network: network, seed: seed)
        let route = router.route(metres: 1_200, from: prospectPark, kinds: [.path, .steps])
        guard route.count > 3 else { return nil }
        let dense = densify(route, everyMetres: 10)
        return Case(name: "A park path",
                    truth: dense,
                    recorded: NetworkRouter.drifted(dense, metres: 8, seed: seed),
                    edges: [], gaps: [], metresOfDrift: 8)
    }

    /// Straight across open grass, nowhere near a path. Nothing should be
    /// snapped: this opens soft ground instead.
    public static func acrossTheLawn(network: StreetNetwork, seed: UInt64) -> Case? {
        let across = NetworkRouter.straight(
            from: GeoCoordinate(latitude: longMeadow.latitude - 0.0016,
                                longitude: longMeadow.longitude - 0.0007),
            to: GeoCoordinate(latitude: longMeadow.latitude + 0.0016,
                              longitude: longMeadow.longitude + 0.0007))
        return Case(name: "Across the lawn",
                    truth: across,
                    recorded: NetworkRouter.drifted(across, metres: 6, seed: seed),
                    edges: [], gaps: [], metresOfDrift: 6)
    }

    /// Over a bridge: a long run with water under it and no other way
    /// across, which is the easiest thing in the world to match and the
    /// easiest to lose if bridges are dropped from the network.
    public static func overTheBridge(network: StreetNetwork, seed: UInt64) -> Case? {
        var best: (edge: Int32, length: Double)?
        for edge in network.edges(near: brooklynBridge, radius: 1_500) {
            let e = network.edges[Int(edge)]
            guard e.isBridge else { continue }
            if best == nil || e.length > best!.length { best = (edge, e.length) }
        }
        guard let bridge = best else { return nil }
        // Walk the bridge itself, then carry on from the far side. Starting
        // at the foot of it and wandering was not good enough: the walk took
        // the approach road and never crossed, which is a fine walk and a
        // useless test.
        var router = NetworkRouter(network: network, seed: seed)
        let crossing = network.points(of: bridge.edge)
        let onward = router.route(metres: 600, fromNode: network.edges[Int(bridge.edge)].to)
        let route = crossing + onward.dropFirst()
        guard route.count > 3 else { return nil }
        let dense = densify(route, everyMetres: 10)
        return Case(name: "Over the bridge",
                    truth: dense,
                    recorded: NetworkRouter.drifted(dense, metres: 9, seed: seed),
                    edges: [bridge.edge], gaps: [], metresOfDrift: 9)
    }

    /// Two streets a short way apart, walked out along one and back along
    /// the other. A snapper that takes each fix on its own merits puts the
    /// whole thing on one street.
    public static func twoParallelStreets(network: StreetNetwork, seed: UInt64) -> Case? {
        var router = NetworkRouter(network: network, seed: seed)
        let out = router.route(metres: 500, from: unionSquare)
        guard out.count > 3, let far = out.last else { return nil }
        let back = router.route(metres: 500, from: GeoCoordinate(
            latitude: far.latitude + 0.0008, longitude: far.longitude))
        guard back.count > 3 else { return nil }
        let joined = densify(out, everyMetres: 10) + densify(back.reversed(), everyMetres: 10)
        return Case(name: "Two close parallel streets",
                    truth: joined,
                    recorded: NetworkRouter.drifted(joined, metres: 14, seed: seed),
                    edges: [], gaps: [], metresOfDrift: 14)
    }

    /// Midtown, where the towers put the error up to twenty metres and keep
    /// it there for a block at a time.
    public static func midtownDrift(network: StreetNetwork, seed: UInt64) -> Case? {
        var router = NetworkRouter(network: network, seed: seed)
        let route = router.route(metres: 1_600, from: midtown)
        guard route.count > 3 else { return nil }
        let dense = densify(route, everyMetres: 10)
        return Case(name: "Midtown drift",
                    truth: dense,
                    recorded: NetworkRouter.drifted(dense, metres: 22, seed: seed),
                    edges: [], gaps: [], metresOfDrift: 22)
    }

    /// Walk, then a subway ride, then walk again somewhere else. The two
    /// halves must never be joined: a line drawn through the tunnel would
    /// paint streets nobody walked.
    public static func subwayGap(network: StreetNetwork, seed: UInt64) -> Case? {
        var router = NetworkRouter(network: network, seed: seed)
        let first = router.route(metres: 500, from: unionSquare)
        let second = router.route(metres: 500, from: timesSquare)
        guard first.count > 3, second.count > 3 else { return nil }
        let a = densify(first, everyMetres: 10)
        let b = densify(second, everyMetres: 10)
        var gaps = [Int](repeating: 8, count: a.count - 1)
        // Eleven minutes underground.
        gaps.append(660)
        gaps.append(contentsOf: [Int](repeating: 8, count: b.count - 1))
        return Case(name: "A subway gap",
                    truth: a + b,
                    recorded: NetworkRouter.drifted(a, metres: 10, seed: seed)
                        + NetworkRouter.drifted(b, metres: 10, seed: seed &+ 99),
                    edges: [], gaps: gaps, metresOfDrift: 10)
    }

    /// Fills in points so no two are further apart than this: a phone
    /// records every few seconds, not every corner.
    public static func densify(_ path: [GeoCoordinate], everyMetres step: Double) -> [GeoCoordinate] {
        guard path.count > 1 else { return path }
        var result: [GeoCoordinate] = [path[0]]
        for index in 1..<path.count {
            let a = path[index - 1], b = path[index]
            let distance = StreetNetwork.metres(a, b)
            let steps = max(1, Int((distance / step).rounded(.up)))
            for part in 1...steps {
                let t = Double(part) / Double(steps)
                result.append(GeoCoordinate(
                    latitude: a.latitude + (b.latitude - a.latitude) * t,
                    longitude: a.longitude + (b.longitude - a.longitude) * t))
            }
        }
        return result
    }
}
#endif

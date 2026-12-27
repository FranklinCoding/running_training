// Test-data generation. Debug builds only: App Review guideline 2.3.1 forbids
// hidden features, so none of this may exist in a Release binary. `swift test`
// builds in debug, so the tests still see it.
#if DEBUG
import Foundation

/// Walks the real street network to make test routes.
///
/// The old generator laid down a grid of its own and walked that. It was
/// fine for volume, and useless for judging snapping: a route that was never
/// on a street cannot be matched to one, and a route invented from the same
/// idea of a grid as the matcher would flatter it. These routes come off the
/// bundled network — the same streets, paths, stairs and bridges a person
/// would be on — and then have GPS error put back on top, so what the app
/// sees is what a phone would have recorded.
public struct NetworkRouter {
    public let network: StreetNetwork
    private var rng: SplitMix64

    public init(network: StreetNetwork, seed: UInt64) {
        self.network = network
        self.rng = SplitMix64(seed: seed)
    }

    // MARK: Finding a place to start

    /// The nearest junction to a point that has somewhere to walk to.
    public func junction(near place: GeoCoordinate, within radius: Double = 400) -> Int32? {
        let nearby = network.edges(near: place, radius: radius)
        var best: Int32?
        var bestDistance = Double.greatestFiniteMagnitude
        for edge in nearby {
            for node in [network.edges[Int(edge)].from, network.edges[Int(edge)].to] {
                let distance = StreetNetwork.metres(network.nodes[Int(node)], place)
                if distance < bestDistance, network.outgoing(node).count >= 2 {
                    bestDistance = distance
                    best = node
                }
            }
        }
        return best
    }

    // MARK: Routes

    /// A walk of about this many metres from a junction near a place,
    /// following streets and paths.
    ///
    /// It prefers to carry straight on and will not turn back the way it
    /// came unless there is nowhere else, which is what a person does and
    /// what makes a route hard to match: long straight runs between
    /// parallel streets are exactly where a snapper goes wrong.
    public mutating func route(metres wanted: Double, from place: GeoCoordinate,
                               kinds: Set<StreetNetwork.Kind>? = nil) -> [GeoCoordinate] {
        guard let start = junction(near: place) else { return [] }
        return route(metres: wanted, fromNode: start, kinds: kinds)
    }

    public mutating func route(metres wanted: Double, fromNode start: Int32,
                               kinds: Set<StreetNetwork.Kind>? = nil) -> [GeoCoordinate] {
        var path: [GeoCoordinate] = [network.nodes[Int(start)]]
        var node = start
        var previous: Int32 = -1
        var walked = 0.0
        var heading: Double?

        while walked < wanted {
            var choices: [(edge: Int32, next: Int32, turn: Double)] = []
            for edge in network.outgoing(node) {
                let e = network.edges[Int(edge)]
                if let kinds, !kinds.contains(e.kind) { continue }
                let next = network.other(edge, from: node)
                if next == previous, network.outgoing(node).count > 1 { continue }
                let bearing = Self.bearing(from: network.nodes[Int(node)],
                                           to: network.nodes[Int(next)])
                let turn = heading.map { Self.difference($0, bearing) } ?? 0
                choices.append((edge, next, turn))
            }
            guard !choices.isEmpty else { break }

            // Straight on is most likely, a turn less so, back the way we
            // came least of all.
            choices.sort { $0.turn < $1.turn }
            let pick: Int
            let roll = rng.nextInt(in: 0...99)
            if roll < 60 || choices.count == 1 {
                pick = 0
            } else if roll < 90 || choices.count == 2 {
                pick = 1 % choices.count
            } else {
                pick = rng.nextInt(in: 0...(choices.count - 1))
            }
            let chosen = choices[pick]

            var points = network.points(of: chosen.edge)
            if network.edges[Int(chosen.edge)].from != node { points.reverse() }
            path.append(contentsOf: points.dropFirst())
            walked += network.edges[Int(chosen.edge)].length
            heading = Self.bearing(from: network.nodes[Int(node)],
                                   to: network.nodes[Int(chosen.next)])
            previous = node
            node = chosen.next
        }
        return path
    }

    /// All the way around a block near a place, so the whole of it fills in.
    public func circuit(near place: GeoCoordinate, largerThan floor: Double = 2_000,
                        smallerThan ceiling: Double = 40_000) -> [GeoCoordinate] {
        let nearby = network.edges(near: place, radius: 600)
        var seen = Set<Int32>()
        var best: (block: Int32, distance: Double)?
        for edge in nearby {
            for block in network.blocksAlong(edge) where !seen.contains(block) {
                seen.insert(block)
                let area = network.blocks[Int(block)].area
                guard area >= floor, area <= ceiling else { continue }
                let ring = network.ring(of: Int(block))
                guard let first = ring.first else { continue }
                let distance = StreetNetwork.metres(first, place)
                if best == nil || distance < best!.distance { best = (block, distance) }
            }
        }
        guard let found = best else { return [] }
        var ring = network.ring(of: Int(found.block))
        if let first = ring.first { ring.append(first) }
        return ring
    }

    /// A straight line between two points, which is what crossing a lawn or
    /// a beach looks like: nowhere near a path for its whole length.
    public static func straight(from a: GeoCoordinate, to b: GeoCoordinate,
                                everyMetres step: Double = 12) -> [GeoCoordinate] {
        let total = StreetNetwork.metres(a, b)
        let steps = max(1, Int(total / step))
        return (0...steps).map { index in
            let t = Double(index) / Double(steps)
            return GeoCoordinate(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                 longitude: a.longitude + (b.longitude - a.longitude) * t)
        }
    }

    // MARK: GPS error

    /// Puts realistic GPS error back onto a clean route.
    ///
    /// Not white noise. A phone's error wanders: it sits ten metres off to
    /// one side for half a block and then drifts back, because the same
    /// satellites are blocked by the same buildings. This is a first-order
    /// walk towards zero with a bit of fresh noise each step, which gives
    /// that slow sideways wander, and it is why a matcher that trusts each
    /// point on its own picks the parallel street.
    public static func drifted(_ path: [GeoCoordinate], metres: Double,
                               seed: UInt64) -> [GeoCoordinate] {
        guard metres > 0 else { return path }
        var rng = SplitMix64(seed: seed)
        // How much of the last error is kept each step: 0.9 over a 25 m
        // sample is an error that takes a couple of hundred metres to
        // forget where it was.
        let memory = 0.9
        let fresh = metres * (1 - memory * memory).squareRoot()
        var east = 0.0, north = 0.0
        return path.map { point in
            east = east * memory + rng.nextGaussian() * fresh
            north = north * memory + rng.nextGaussian() * fresh
            let latitude = point.latitude + north / StreetNetwork.metresPerDegree
            let longitude = point.longitude
                + east / (StreetNetwork.metresPerDegree * StreetNetwork.longitudeScale)
            return GeoCoordinate(latitude: latitude, longitude: longitude)
        }
    }

    // MARK: Small sums

    static func bearing(from a: GeoCoordinate, to b: GeoCoordinate) -> Double {
        let east = (b.longitude - a.longitude) * StreetNetwork.longitudeScale
        let north = b.latitude - a.latitude
        return atan2(east, north) * 180 / .pi
    }

    static func difference(_ a: Double, _ b: Double) -> Double {
        var d = abs(a - b).truncatingRemainder(dividingBy: 360)
        if d > 180 { d = 360 - d }
        return d
    }
}
#endif

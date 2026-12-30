import Foundation

/// A route somebody drew for themselves, snapped to real streets.
public struct DrawnRoute: Sendable, Equatable {
    /// The streets it runs along, in order.
    public var route: [Int32]
    /// Its shape as coordinates, for drawing without the network.
    public var shape: [GeoCoordinate]
    public var metres: Double

    public init(route: [Int32], shape: [GeoCoordinate], metres: Double) {
        self.route = route
        self.shape = shape
        self.metres = metres
    }
}

extension RouteGuesser {
    /// How far from a tap a street may be and still be the street meant.
    ///
    /// A finger is about this wide on a map at street zoom, and a tap
    /// further than this from anything is a tap on a park or a river
    /// rather than a street that was missed.
    public static let tapReaches: Double = 60

    /// Turns a line somebody drew with a finger into a route along real
    /// streets.
    ///
    /// Each tap is pulled onto the nearest junction and consecutive
    /// junctions are joined by the shortest walkable way between them, so
    /// dragging roughly along an avenue gives the avenue and not the
    /// wobble of the finger. Taps that land on nothing are dropped rather
    /// than guessed at; a drag across a park contributes nothing and the
    /// line simply continues from the last street that was real.
    ///
    /// It returns nil rather than a straight line when two taps cannot be
    /// joined on foot. A line that leaves the network is the one thing
    /// this must not produce: the whole point of snapping is that what
    /// gets counted is street somebody could have walked.
    public func draw(through taps: [GeoCoordinate]) -> DrawnRoute? {
        var anchors: [(node: Int32, place: GeoCoordinate)] = []
        for tap in taps {
            guard let found = nearestJunction(to: tap) else { continue }
            if anchors.last?.node != found.node { anchors.append(found) }
        }
        guard anchors.count >= 2 else { return nil }

        var route: [Int32] = []
        for (from, to) in zip(anchors, anchors.dropFirst()) {
            // Generous, because a drag may skip a long way between taps,
            // but not unbounded: a path four times the straight line is
            // the finger having wandered off, not a detour.
            let crow = Geo.distance(from.place, to.place)
            guard let leg = shortest(from: from.node, to: to.node,
                                     ceiling: max(400, crow * 4)) else { return nil }
            for edge in leg where route.last != edge { route.append(edge) }
        }
        guard !route.isEmpty else { return nil }

        var shape: [GeoCoordinate] = []
        for edge in route {
            for point in network.points(of: edge) where shape.last != point {
                shape.append(point)
            }
        }
        return DrawnRoute(route: route, shape: shape, metres: length(of: route))
    }

    /// Whole streets rather than parts of them: a route somebody drew was
    /// walked end to end by their own account, with no fix to trim it to.
    public func runs(forDrawn route: [Int32]) -> [MapMatcher.Run] {
        route.map { edge in
            MapMatcher.Run(edge: edge, from: 0, to: Double(network.edges[Int(edge)].length),
                           confidence: 1.0)
        }
    }

    /// The junction nearest a point, within `tapReaches`, and where it is.
    ///
    /// A junction rather than a place along a street, because a route is
    /// made of whole streets joined end to end, and a tap halfway down a
    /// block means the block.
    func nearestJunction(to point: GeoCoordinate) -> (node: Int32, place: GeoCoordinate)? {
        var best: (node: Int32, place: GeoCoordinate, distance: Double)?
        for edge in network.edges(near: point, radius: Self.tapReaches) {
            let e = network.edges[Int(edge)]
            let points = network.points(of: edge)
            guard let head = points.first, let tail = points.last else { continue }
            for (node, place) in [(e.from, head), (e.to, tail)] {
                let away = Geo.distance(place, point)
                if away <= Self.tapReaches, away < (best?.distance ?? .infinity) {
                    best = (node, place, away)
                }
            }
        }
        guard let best else { return nil }
        return (best.node, best.place)
    }
}

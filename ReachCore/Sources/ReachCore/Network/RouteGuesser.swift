import Foundation

/// What was decided about one gap.
public struct RouteGuess: Sendable, Equatable {
    public enum Verdict: String, Codable, Sendable {
        /// One route is clearly better than the rest. Drawn and counted
        /// like a walk, but marked as inferred.
        case filled
        /// Several routes are about as likely. Drawn as a soft area and
        /// counted towards nothing.
        case unsure
        /// A vehicle, or too little evidence. Left as a gap, which is
        /// always better than a wrong street.
        case left
    }

    public var verdict: Verdict
    /// How many walkable routes were weighed. One means the network left
    /// no choice, which is itself a kind of evidence.
    public var considered: Int = 0
    /// The winning route, or the plausible ones when unsure.
    public var routes: [[Int32]]
    /// How far ahead the winner was, as a probability-like number.
    public var confidence: Double
    /// Why it came out this way, in words, for the log and for Settings.
    public var reason: String

    public static func left(_ reason: String, considered: Int = 0) -> RouteGuess {
        RouteGuess(verdict: .left, considered: considered, routes: [],
                   confidence: 0, reason: reason)
    }
}

/// Guesses the route across a gap from what Core Motion remembers.
///
/// The rule throughout is that a gap is better than a wrong street. A
/// painted street is a claim about somebody's life; an empty one is only
/// an absence. So this refuses far more often than it guesses, and
/// everything it does guess is marked and can be thrown away.
public struct RouteGuesser: Sendable {
    public struct Configuration: Sendable {
        /// Slowest and fastest believable walking, in metres per second.
        public var slowest: Double = 0.5
        public var fastest: Double = 2.6
        /// A route longer than this multiple of the straight line is a
        /// detour nobody took to get from one fix to the next.
        public var wanderLimit: Double = 2.5
        /// How many routes to look at.
        public var candidates: Int = 6
        /// The winner must be at least this much more likely than the
        /// runner-up to be drawn as a street.
        public var clearMargin: Double = 2.0
        /// Below this, even the winner is not worth drawing.
        public var floor: Double = 0.18
        /// Fewer steps than this per metre means something carried you.
        public var leastStepsPerMetre: Double = 0.8

        public init() {}
    }

    public let configuration: Configuration
    private let network: StreetNetwork

    public init(network: StreetNetwork, configuration: Configuration = .init()) {
        self.network = network
        self.configuration = configuration
    }

    public func guess(_ gap: Gap, witness: GapWitness) -> RouteGuess {
        // Anything with an engine or wheels: leave it alone. A bus route
        // painted as a walk is exactly the lie this must not tell.
        if witness.touchedAVehicle {
            return .left("Core Motion saw a vehicle")
        }
        guard witness.asked else { return .left("no motion history was kept") }

        let walked = witness.seconds(of: .walking) + witness.seconds(of: .running)
        guard walked >= min(45, witness.seconds * 0.5) else {
            return .left("too little of it was walking")
        }

        // The pedometer is the independent witness. Without it there is
        // nothing to tell one plausible route from another.
        guard let steps = witness.steps, steps > 40 else {
            return .left("not enough steps to place")
        }
        if let stride = witness.stride, stride > 1.3 {
            return .left("too much distance for the steps")
        }

        // How far the walking itself says you went, preferring the
        // pedometer's own figure over one worked out from the steps.
        let paced = witness.metres ?? Double(steps) * 0.72
        guard paced >= gap.crow * 0.75 else {
            return .left("the steps do not cover the distance")
        }
        if Double(steps) / max(paced, 1) < configuration.leastStepsPerMetre {
            return .left("too few steps for the distance")
        }

        let (routes, slack) = candidates(for: gap, paced: paced)
        guard !routes.isEmpty else { return .left("no walkable route joins the two ends") }

        let scored = routes.map { route in
            (route: route, length: length(of: route),
             score: score(route, gap: gap, paced: paced, steps: steps, witness: witness))
        }.filter { $0.score > 0 }.sorted { $0.score > $1.score }
        guard let best = scored.first else {
            return .left("no route fits what the pedometer says")
        }

        // What is actually known is a distance: the pedometer's, good to a
        // few per cent. Everything else in the score — fewer turns, a
        // sensible direction — is a preference about how people walk, not
        // a measurement of where this person did. Those order the list.
        // They are never allowed to promote a route to a painted street,
        // because in a grid they would always find a reason to pick one,
        // and the reason would be made up.
        // The pedometer's few per cent, plus how far the two ends of the
        // gap sat from the junctions the route had to start and finish at.
        // A route is measured junction to junction while the walk began
        // and ended mid-street, and pretending that error away is how a
        // route a block too long comes to look like the only one that fits.
        let tolerance = max(30.0, paced * 0.10) + slack
        let fits = scored.filter { abs($0.length - paced) <= tolerance }
        guard let best = fits.first else {
            return .left("no route matches the distance walked", considered: scored.count)
        }
        let total = scored.reduce(0) { $0 + $1.score }
        let share = best.score / max(total, .leastNonzeroMagnitude)

        if fits.count == 1 {
            // And the nearest route that did not fit has to be clearly
            // out, not a hair outside the tolerance.
            let nearestMiss = scored.filter { $0.route != best.route }
                .map { abs($0.length - paced) }.min()
            if let nearestMiss, nearestMiss < tolerance * 2 {
                return RouteGuess(verdict: .unsure, considered: scored.count,
                                  routes: [best.route] + scored.filter {
                                      $0.route != best.route
                                      && abs($0.length - paced) < tolerance * 2
                                  }.prefix(3).map(\.route),
                                  confidence: share,
                                  reason: "another route is nearly as good a fit")
            }
            return RouteGuess(verdict: .filled, considered: scored.count, routes: [best.route],
                              confidence: share,
                              reason: "only one route is the right length")
        }

        // Too many ways it could have gone to draw anything meaningful.
        guard fits.count <= 4 else {
            return .left("\(fits.count) routes are the right length", considered: scored.count)
        }

        // A handful fit. Draw them soft, counting towards nothing.
        return RouteGuess(verdict: .unsure, considered: scored.count, routes: fits.map(\.route),
                          confidence: share,
                          reason: "\(fits.count) routes are all the right length")
    }

    // MARK: Scoring

    /// How well a route matches everything that is known, as a number
    /// where bigger is better and zero means impossible.
    public func length(of route: [Int32]) -> Double {
        route.reduce(0.0) { $0 + Double(network.edges[Int($1)].length) }
    }

    private func score(_ route: [Int32], gap: Gap, paced: Double,
                       steps: Int, witness: GapWitness) -> Double {
        let length = length(of: route)
        guard length > 0 else { return 0 }

        // Impossible on its face.
        let speed = length / max(gap.seconds, 1)
        guard speed >= configuration.slowest, speed <= configuration.fastest else { return 0 }
        // Not measured against the straight line: a loop has none.
        guard length <= paced * 1.4 + 100 else { return 0 }

        // The pedometer walked a certain distance. A route much longer or
        // shorter than that is the wrong route, and this is the strongest
        // thing we know.
        let byDistance = closeness(length, paced, tolerance: 0.12)

        // Steps, independently: at this route's length, how many steps
        // should there have been?
        let stride = witness.stride ?? 0.72
        let expected = length / max(stride, 0.4)
        let bySteps = closeness(Double(steps), expected, tolerance: 0.3)

        // The time has to work at an ordinary pace, not merely a possible one.
        let byTime = closeness(speed, 1.35, tolerance: 0.5)

        // A route that sets off the wrong way is unlikely even if it ends
        // in the right place.
        let byDirection = directionAgreement(route, gap: gap)

        // Among routes that fit equally, people take the simpler one.
        let byTurns = 1.0 / (1.0 + 0.12 * Double(turns(in: route)))

        return byDistance * bySteps * byTime * byDirection * byTurns
    }

    /// 1 when the two agree, falling away smoothly as they differ.
    private func closeness(_ got: Double, _ wanted: Double, tolerance: Double) -> Double {
        guard wanted > 0 else { return 0 }
        let error = abs(got - wanted) / wanted
        return exp(-(error * error) / (2 * tolerance * tolerance))
    }

    /// Whether the route leaves in roughly the direction of the far end.
    private func directionAgreement(_ route: [Int32], gap: Gap) -> Double {
        guard gap.crow > 30, let first = route.first else { return 1 }
        let edge = network.edges[Int(first)]
        let a = network.nodes[Int(edge.from)], b = network.nodes[Int(edge.to)]
        let along = Geo.bearing(from: a, to: b)
        let wanted = Geo.bearing(from: gap.before.coordinate, to: gap.after.coordinate)
        // Either way along the edge is fine; it is the axis that matters.
        let off = min(angle(along, wanted), angle(along + 180, wanted))
        return 0.35 + 0.65 * max(0, cos(off * .pi / 180))
    }

    private func angle(_ a: Double, _ b: Double) -> Double {
        var d = abs(a - b).truncatingRemainder(dividingBy: 360)
        if d > 180 { d = 360 - d }
        return d
    }

    private func turns(in route: [Int32]) -> Int {
        guard route.count > 1 else { return 0 }
        var count = 0
        for (a, b) in zip(route, route.dropFirst()) {
            let first = network.edges[Int(a)], second = network.edges[Int(b)]
            let one = Geo.bearing(from: network.nodes[Int(first.from)], to: network.nodes[Int(first.to)])
            let two = Geo.bearing(from: network.nodes[Int(second.from)], to: network.nodes[Int(second.to)])
            if angle(one, two) > 35 { count += 1 }
        }
        return count
    }

    // MARK: Candidate routes

    /// Several distinct walkable routes between the two ends, found by
    /// taking the shortest and then making its streets expensive so the
    /// next search has to go another way.
    func candidates(for gap: Gap, paced: Double) -> (routes: [[Int32]], slack: Double) {
        let starts = network.edges(near: gap.before.coordinate, radius: 40)
        let ends = Set(network.edges(near: gap.after.coordinate, radius: 40))
        guard let from = nearestNode(to: gap.before.coordinate, among: starts),
              let to = nearestNode(to: gap.after.coordinate, among: Array(ends)) else {
            return ([], 0)
        }
        // How much of each end of the route was never walked, because the
        // walk started and stopped between junctions.
        let slack = Geo.distance(network.nodes[Int(from)], gap.before.coordinate)
            + Geo.distance(network.nodes[Int(to)], gap.after.coordinate)

        // How long a candidate may be. Bounded by the distance the
        // pedometer says was walked, not by the straight line between the
        // ends — go round a block and back and the straight line is zero
        // while the walk is half a kilometre, and a limit built on the
        // straight line finds nothing at all.
        let limit = paced * 1.4 + 100
        guard let best = shortest(from: from, to: to, ceiling: limit, penalties: [:]),
              length(of: best) <= limit else { return ([], slack) }
        var found = [best]

        // Alternatives are found by shutting one street of the best route
        // at a time and asking again. Making the whole route expensive
        // instead — the obvious thing, and what this did first — pushes
        // the search into long detours, when the route that actually
        // competes in a grid is the same length: along then across is
        // exactly as far as across then along. Those are the ones that
        // have to be weighed, because those are the ones the pedometer
        // cannot tell apart.
        let spread = max(1, best.count / configuration.candidates)
        for index in Swift.stride(from: 0, to: best.count, by: spread) {
            guard found.count < configuration.candidates else { break }
            let shut = [best[index]: 10_000.0]
            guard let other = shortest(from: from, to: to, ceiling: limit,
                                       penalties: shut) else { continue }
            guard length(of: other) <= limit, !found.contains(other) else { continue }
            found.append(other)
        }
        return (found, slack)
    }

    private func nearestNode(to point: GeoCoordinate, among edges: [Int32]) -> Int32? {
        var best: (node: Int32, distance: Double)?
        for edge in edges {
            let e = network.edges[Int(edge)]
            for node in [e.from, e.to] {
                let d = Geo.distance(network.nodes[Int(node)], point)
                if best == nil || d < best!.distance { best = (node, d) }
            }
        }
        return best?.node
    }

    /// Plain Dijkstra over the walkable network, with optional per-edge
    /// multipliers so alternatives can be asked for.
    private func shortest(from: Int32, to: Int32, ceiling: Double,
                          penalties: [Int32: Double]) -> [Int32]? {
        guard from != to else { return nil }
        var best: [Int32: Double] = [from: 0]
        var cameBy: [Int32: (node: Int32, edge: Int32)] = [:]
        var queue = SmallHeap()
        queue.push(node: from, cost: 0)
        var visits = 0

        while let (node, cost) = queue.pop() {
            visits += 1
            if visits > 20_000 || cost > ceiling { break }
            if let known = best[node], cost > known { continue }
            if node == to { break }
            for edge in network.outgoing(node) {
                let e = network.edges[Int(edge)]
                let far = e.from == node ? e.to : e.from
                let step = Double(e.length) * (penalties[edge] ?? 1)
                let total = cost + step
                guard total <= ceiling else { continue }
                if let known = best[far], known <= total { continue }
                best[far] = total
                cameBy[far] = (node, edge)
                queue.push(node: far, cost: total)
            }
        }
        guard best[to] != nil else { return nil }

        var route: [Int32] = []
        var node = to
        while node != from, let step = cameBy[node] {
            route.append(step.edge)
            node = step.node
            if route.count > 400 { return nil }
        }
        return route.reversed()
    }
}

/// A binary heap, kept here so the guesser does not reach into the
/// matcher's internals.
private struct SmallHeap {
    private var items: [(node: Int32, cost: Double)] = []

    mutating func push(node: Int32, cost: Double) {
        items.append((node, cost))
        var child = items.count - 1
        while child > 0 {
            let parent = (child - 1) / 2
            guard items[child].cost < items[parent].cost else { break }
            items.swapAt(child, parent)
            child = parent
        }
    }

    mutating func pop() -> (Int32, Double)? {
        guard !items.isEmpty else { return nil }
        let top = items[0]
        items[0] = items[items.count - 1]
        items.removeLast()
        var parent = 0
        while true {
            let left = 2 * parent + 1, right = left + 1
            var smallest = parent
            if left < items.count, items[left].cost < items[smallest].cost { smallest = left }
            if right < items.count, items[right].cost < items[smallest].cost { smallest = right }
            guard smallest != parent else { break }
            items.swapAt(parent, smallest)
            parent = smallest
        }
        return (top.node, top.cost)
    }
}

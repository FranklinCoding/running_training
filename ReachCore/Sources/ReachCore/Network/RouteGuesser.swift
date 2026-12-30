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
        /// How well each end of a gap has to be known before a route is
        /// drawn between them.
        public var endsKnownTo: Double = 35

        /// How many routes to weigh.
        ///
        /// Worth more than it looks. Matching on length only identifies a
        /// route if the true one is among the candidates — when it is
        /// missing, a wrong route of about the right length wins
        /// unopposed, which is where every bad fill came from. Looking at
        /// more routes makes that less likely, and costs nothing when it
        /// does happen anyway: extra routes of the same length produce a
        /// tie, and a tie is drawn soft rather than claimed.
        public var candidates: Int = 14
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
    /// Not private: drawing a route by hand reads the same streets.
    let network: StreetNetwork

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

        // Both ends have to be known well enough to anchor a route. After
        // a long rest the fix either side of a gap can be a coarse one,
        // and a route drawn from a hundred-metre fix starts on whichever
        // street that error happened to land on.
        let worst = max(gap.before.horizontalAccuracy, gap.after.horizontalAccuracy)
        guard worst > 0, worst <= configuration.endsKnownTo else {
            return .left("the ends of the gap are not pinned down well enough")
        }

        let (routes, lengths, exhausted) = candidates(for: gap, paced: paced)
        guard !routes.isEmpty else { return .left("no walkable route joins the two ends") }

        let scored = zip(routes, lengths).map { route, walked in
            (route: route, length: walked,
             score: score(route, walked: walked, gap: gap, paced: paced,
                          steps: steps, witness: witness))
        }.filter { $0.score > 0 }.sorted {
            // Score first, then length, then the streets themselves: any
            // two routes must always come out in the same order.
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.length != $1.length { return $0.length < $1.length }
            return streets(of: $0.route).lexicographicallyPrecedes(streets(of: $1.route))
        }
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
        // The pedometer's few per cent, and nothing else: the ends of the
        // route are measured now rather than allowed for by widening this.
        let tolerance = max(30.0, paced * 0.10)
        let fits = scored.filter { abs($0.length - paced) <= tolerance }
        guard let best = fits.first else {
            return .left("no route matches the distance walked", considered: scored.count)
        }
        let total = scored.reduce(0) { $0 + $1.score }
        let share = best.score / max(total, .leastNonzeroMagnitude)

        if fits.count == 1 {
            // And the nearest route that did not fit has to be clearly
            // out, not a hair outside the tolerance.
            let others = scored.filter { $0.route != best.route }
            let nearestMiss = others.map { abs($0.length - paced) }.min()
            let nearMisses = others.filter { abs($0.length - paced) < tolerance * 2 }
            if let nearestMiss, nearestMiss < tolerance * 2 {
                let alternatives = nearMisses.prefix(3).map(\.route)
                return RouteGuess(verdict: .unsure, considered: scored.count,
                                  routes: [best.route] + alternatives,
                                  confidence: share,
                                  reason: "another route is nearly as good a fit")
            }
            // Filling a gap in says only one route fits. That is worth
            // nothing if the search stopped at its own limit, because the
            // route actually walked may be among those never looked at.
            guard exhausted else {
                return RouteGuess(verdict: .unsure, considered: scored.count,
                                  routes: [best.route], confidence: share,
                                  reason: "one route fits, but there may be others unlooked at")
            }
            // And only a route that stays on named streets the whole way
            // may be claimed outright.
            guard followsNamedStreets(best.route) else {
                return RouteGuess(verdict: .unsure, considered: scored.count,
                                  routes: [best.route], confidence: share,
                                  reason: "the only fit leaves the street grid")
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

    /// A route as a list of streets rather than a list of edges.
    ///
    /// A street is a roadway and its two pavements. Compared edge by
    /// edge, walking up one pavement and walking up the other are two
    /// different routes — so the guesser was counting a street against
    /// itself, finding three or four "rivals" that were all the same
    /// street, and refusing to fill in gaps where there was in truth only
    /// one way to go.
    public func streets(of route: [Int32]) -> [Int32] {
        var named: [Int32] = []
        for edge in route {
            // Crossings are left out. Walking up an avenue you cross a
            // side street at every block, and which side you cross on is
            // not a decision about where you went — but it puts the side
            // street's name into the sequence, so the same walk up the
            // same avenue comes back as a dozen different "routes", all
            // within a metre or two of each other. Then every one of them
            // fits the pedometer and the gap is refused for having too
            // many answers, when there was only ever one.
            guard network.edges[Int(edge)].kind != .crossing else { continue }
            let street = network.street(of: edge)
            if named.last != street { named.append(street) }
        }
        return named
    }

    /// Not private, because suggesting routes to be confirmed scores them
    /// the same way as guessing them outright; only what is done with the
    /// order afterwards differs.
    func score(_ route: [Int32], walked length: Double, gap: Gap, paced: Double,
                       steps: Int, witness: GapWitness) -> Double {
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

    /// Turns between one street and the next, not between one edge and
    /// the next: a street bending round a corner is not a decision.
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
    func candidates(for gap: Gap, paced: Double)
        -> (routes: [[Int32]], lengths: [Double], exhausted: Bool) {
        guard let start = anchor(at: gap.before.coordinate),
              let finish = anchor(at: gap.after.coordinate) else { return ([], [], false) }

        func walked(_ route: [Int32]) -> Double {
            max(0, length(of: route) + endsAdjustment(route, start: start, finish: finish))
        }

        // The band of lengths the pedometer allows, and a bound for the
        // search that is generous enough to contain it whichever way the
        // ends adjustment goes.
        let tolerance = max(30.0, paced * 0.10)
        let band = (paced - tolerance)...(paced + tolerance)
        let reach = band.upperBound + start.partial + finish.partial + 1

        let found = kShortest(from: start.node, to: finish.node, reach: reach,
                              band: band, walked: walked)
        let routes = found.paths.filter { walked($0) <= reach }
        return (routes, routes.map(walked), found.exhausted)
    }

    /// A guessed route as stretches of street, trimmed at both ends to
    /// the gap itself.
    ///
    /// Without the trimming a gap that began halfway down a block lights
    /// the whole block, which claims ground on the strength of where the
    /// routing happened to start rather than where anybody walked. The
    /// confidence decides what becomes of it downstream: a sure run lights
    /// a street and counts, an unsure one is drawn soft and counts
    /// towards nothing.
    public func runs(for route: [Int32], gap: Gap, confident: Bool) -> [MapMatcher.Run] {
        guard !route.isEmpty else { return [] }
        let confidence = confident ? 1.0 : 0.2
        let start = anchor(at: gap.before.coordinate)
        let finish = anchor(at: gap.after.coordinate)
        var runs: [MapMatcher.Run] = []
        for (index, edge) in route.enumerated() {
            let length = Double(network.edges[Int(edge)].length)
            var from = 0.0, to = length
            // Only the part of the first street beyond where the walk
            // actually began.
            if index == 0, let start, sameStretch(edge, start.edge) {
                if start.node == network.edges[Int(edge)].from {
                    from = min(start.along, length)
                } else {
                    to = max(0, start.along)
                }
            }
            if index == route.count - 1, let finish, sameStretch(edge, finish.edge) {
                if finish.node == network.edges[Int(edge)].to {
                    to = max(from, min(finish.along, length))
                } else {
                    from = max(from, min(finish.along, length))
                }
            }
            guard to - from > 0.5 else { continue }
            runs.append(MapMatcher.Run(edge: edge, from: from, to: to,
                                       confidence: confidence))
        }
        return runs
    }

    /// Genuinely different routes, by Yen's method, in increasing length
    /// until the pedometer's band has been passed.
    ///
    /// Two earlier versions got this wrong in opposite ways. The first
    /// shut one street of the shortest route and asked again, which keeps
    /// returning versions of the same journey. The second ran Yen's but
    /// stopped at the fourteen shortest — and a walk that took a detour is
    /// longer than all fourteen, so the route actually walked was never
    /// among the candidates and the gap was refused for "matching no
    /// route" when the truth was that nobody had looked.
    ///
    /// What is wanted is not the shortest routes but the routes of about
    /// the right length, so the search runs until the next one would be
    /// longer than the pedometer allows. Then "only one route fits" is a
    /// statement about every route there is, which is what filling a gap
    /// in claims.
    ///
    /// `exhausted` says the search passed the top of the band rather than
    /// running out of budget.
    private func kShortest(from: Int32, to: Int32, reach: Double,
                           band: ClosedRange<Double>,
                           walked: ([Int32]) -> Double) -> (paths: [[Int32]], exhausted: Bool) {
        guard let first = shortest(from: from, to: to, ceiling: reach) else {
            // Nowhere to go is a complete answer.
            return ([], true)
        }
        var accepted = [first]
        var seen = Set([streets(of: first)])
        var potential: [(path: [Int32], cost: Double)] = []
        var searches = 0
        var exhausted = true
        var fits = walked(first) >= band.lowerBound && walked(first) <= band.upperBound ? 1 : 0

        while true {
            // Once five routes fit, nothing can be claimed however many
            // more there are, so there is no point finding them.
            if fits > 4 { break }
            guard let last = accepted.last else { break }
            let nodes = nodeSequence(of: last, from: from)
            var ranOut = false
            for spur in 0..<max(0, nodes.count - 1) {
                if searches >= Self.searchBudget {
                    exhausted = false
                    ranOut = true
                    break
                }
                let root = Array(last.prefix(spur))
                var bannedEdges = Set<Int32>()
                // Anything that would retrace a route already found from
                // this same point.
                for path in accepted where Array(path.prefix(spur)) == root {
                    if path.count > spur { bannedEdges.insert(path[spur]) }
                }
                // And the junctions already used, so the answer cannot
                // double back through the route it is meant to differ from.
                let bannedNodes = Set(nodes.prefix(spur))
                searches += 1
                guard let tail = shortest(from: nodes[spur], to: to, ceiling: reach,
                                          bannedEdges: bannedEdges,
                                          bannedNodes: bannedNodes) else { continue }
                let whole = root + tail
                guard whole.count <= 400 else { continue }
                let cost = length(of: whole)
                guard cost <= reach else { continue }
                guard !seen.contains(streets(of: whole)) else { continue }
                guard !potential.contains(where: { $0.path == whole }) else { continue }
                potential.append((whole, cost))
            }
            if ranOut { break }
            guard !potential.isEmpty else { break }
            // A total order, not just by cost. Routes of equal length are
            // everywhere in a grid — along then across is exactly as far
            // as across then along — and Swift's sort is not stable, so
            // ties alone were enough to make the same gap come out filled
            // on one run and unsure on the next.
            potential.sort {
                if $0.cost != $1.cost { return $0.cost < $1.cost }
                return streets(of: $0.path).lexicographicallyPrecedes(streets(of: $1.path))
            }
            let next = potential.removeFirst()
            // Past the top of the band: every route from here on is longer
            // than the pedometer allows, so the band has been enumerated.
            if walked(next.path) > band.upperBound, fits > 0 { break }
            seen.insert(streets(of: next.path))
            accepted.append(next.path)
            let length = walked(next.path)
            if length >= band.lowerBound, length <= band.upperBound { fits += 1 }
            // A hard stop, in case the band is wide and the grid is dense.
            if accepted.count >= Self.mostRoutes { exhausted = false; break }
        }

        // One route per sequence of streets: a roadway and its own
        // pavements are the same way of going.
        //
        // Kept in the order they were found, and not pulled out of a
        // dictionary: coming out of one, the same gap could be filled in
        // on one run and left alone on the next, because two routes of
        // equal score were ordered differently. A verdict about a walk
        // must not depend on how a hash table felt.
        var seenStreets = Set<[Int32]>()
        var unique: [[Int32]] = []
        for path in accepted where seenStreets.insert(streets(of: path)).inserted {
            unique.append(path)
        }
        return (unique, exhausted)
    }

    /// The most routes to hold at once.
    private static let mostRoutes = 60

    /// How many searches one gap may cost. Yen's runs a search for every
    /// point on every route it accepts, which on a long gap is thousands.
    private static let searchBudget = 600

    /// The junctions a route passes through, in order.
    private func nodeSequence(of route: [Int32], from: Int32) -> [Int32] {
        var nodes = [from]
        var node = from
        for edge in route {
            let e = network.edges[Int(edge)]
            node = e.from == node ? e.to : e.from
            nodes.append(node)
        }
        return nodes
    }

    /// Where a fix sits on the network: the junction a route through it
    /// has to run from, and how much of its own street lies between the
    /// two. That last part used to be thrown away and smuggled back as
    /// slack in the tolerance; counting it properly is the difference
    /// between a route measured junction to junction and one measured
    /// from where somebody actually was.
    private struct Anchor {
        var node: Int32
        /// The edge the fix sits on.
        var edge: Int32
        /// Metres from that edge's own start to the fix.
        var along: Double
        /// Metres from the fix's place on that street to the junction.
        var partial: Double
    }

    /// How much to add to or take off a junction-to-junction route to get
    /// the distance actually walked.
    ///
    /// Which way round it goes depends on where the route sets off. If it
    /// begins along the very street the fix was standing on, the route
    /// counts the whole of that street while the walk covered only part
    /// of it, so the rest comes off. If it begins anywhere else, the walk
    /// included getting to the junction first, so that goes on. Adding it
    /// both ways — which is what the first version did — makes every
    /// route about fifty metres too long, and then nothing matches the
    /// pedometer and every gap is refused.
    private func endsAdjustment(_ route: [Int32], start: Anchor, finish: Anchor) -> Double {
        var delta = 0.0
        if let first = route.first, sameStretch(first, start.edge) {
            delta -= start.partial
        } else {
            delta += start.partial
        }
        if let last = route.last, sameStretch(last, finish.edge) {
            delta -= finish.partial
        } else {
            delta += finish.partial
        }
        return delta
    }

    /// Whether a route stays on named city streets the whole way.
    ///
    /// Only such a route may be filled in. Park paths, steps, plazas and
    /// unnamed tracks are where the guessing goes wrong: a park offers
    /// several ways round of much the same length, and steps and distance
    /// cannot separate them, so a wrong one of the right length wins
    /// unopposed. A street grid at least constrains the answer. Those
    /// routes can still be drawn soft as one possibility among several;
    /// they may not be claimed.
    public func followsNamedStreets(_ route: [Int32]) -> Bool {
        guard !route.isEmpty else { return false }
        for edge in route {
            let e = network.edges[Int(edge)]
            // A pavement or crossing is judged by the road it belongs to.
            let roadway = e.parent >= 0 ? e.parent : edge
            switch network.edges[Int(roadway)].kind {
            case .smallStreet, .street, .avenue:
                break
            case .path, .steps, .plaza, .sidewalk, .crossing:
                return false
            }
            guard network.name(of: roadway) != nil else { return false }
        }
        return true
    }

    /// The same piece of road: one block of it, not the whole street.
    ///
    /// By street would be too coarse here — a mile of avenue is one
    /// street, so a fix three blocks back would look like it was on the
    /// route's first block and have its distance taken off instead of
    /// added. A roadway and its own pavement are the same stretch; the
    /// next block along is not.
    private func sameStretch(_ a: Int32, _ b: Int32) -> Bool {
        if a == b { return true }
        let first = network.edges[Int(a)], second = network.edges[Int(b)]
        let aParent = first.parent >= 0 ? first.parent : a
        let bParent = second.parent >= 0 ? second.parent : b
        return aParent == bParent
    }

    private func anchor(at point: GeoCoordinate) -> Anchor? {
        var best: (edge: Int32, distance: Double, along: Double)?
        for edge in network.edges(near: point, radius: 45) {
            let (distance, along) = network.closest(on: edge, to: point)
            if best == nil || distance < best!.distance {
                best = (edge, distance, along)
            }
        }
        guard let best else { return nil }
        let e = network.edges[Int(best.edge)]
        let length = Double(e.length)
        // Out by whichever end of this street is nearer.
        if best.along <= length / 2 {
            return Anchor(node: e.from, edge: best.edge, along: best.along,
                          partial: best.along)
        }
        return Anchor(node: e.to, edge: best.edge, along: best.along,
                      partial: max(0, length - best.along))
    }

    /// Not private: drawing a route by hand joins the junctions somebody
    /// tapped by the same shortest walkable way.
    func shortest(from: Int32, to: Int32, ceiling: Double,
                          bannedEdges: Set<Int32> = [],
                          bannedNodes: Set<Int32> = []) -> [Int32]? {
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
            for edge in network.outgoing(node) where !bannedEdges.contains(edge) {
                let e = network.edges[Int(edge)]
                let far = e.from == node ? e.to : e.from
                guard !bannedNodes.contains(far) else { continue }
                let total = cost + Double(e.length)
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

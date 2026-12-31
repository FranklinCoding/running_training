import Foundation

/// Routes to offer somebody for a gap, for them to accept or reject.
///
/// This is a different job from `RouteGuesser.guess`, and the difference
/// is who decides. Guessing has to be right on its own, because nobody
/// checks it; measured on fresh ground it was right 92.7% of the time,
/// which is why it is switched off. Suggesting only has to be worth
/// looking at, because the person who walked there says yes or no. So the
/// bar is lower and the result is a question rather than an answer.
///
/// What does not change is the rule about vehicles. A route offered
/// across a bus ride is still a wrong street being put in front of
/// somebody as though it were theirs, and people say yes to things.
public struct RouteSuggestion: Sendable, Equatable {
    /// Up to three routes, best first. Empty means nothing to offer.
    public var routes: [[Int32]]
    /// How long each of them is, in metres, in the same order.
    public var lengths: [Double]
    /// Why it came out this way, in words, to show under the question.
    public var reason: String
    /// Whether drawing one by hand should be offered.
    ///
    /// False only where the gap was travelled rather than walked. Nothing
    /// else is a reason to refuse: having no evidence means there is
    /// nothing to suggest, not that the person has forgotten where they
    /// went.
    public var mayDraw: Bool
    /// How far the pedometer says they went, when it can say. Shown with
    /// the routes so the lengths mean something.
    public var pacedMetres: Double?

    public init(routes: [[Int32]], lengths: [Double], reason: String,
                mayDraw: Bool, pacedMetres: Double? = nil) {
        self.routes = routes
        self.lengths = lengths
        self.reason = reason
        self.mayDraw = mayDraw
        self.pacedMetres = pacedMetres
    }

    public static func nothing(_ reason: String, mayDraw: Bool = true) -> RouteSuggestion {
        RouteSuggestion(routes: [], lengths: [], reason: reason, mayDraw: mayDraw)
    }

    public var isEmpty: Bool { routes.isEmpty }
}

extension RouteGuesser {
    /// The most this will ever put in front of somebody at once.
    ///
    /// Three, because a question with three answers can be looked at and
    /// one with eight cannot, and because past three the routes are
    /// variations of each other rather than real alternatives.
    public static let mostSuggestions = 3

    /// How far a route may be from what the pedometer says and still be
    /// worth offering.
    ///
    /// Wider than the tolerance guessing uses, on purpose. Guessing has to
    /// be sure, so it works inside the pedometer's own few per cent.
    /// Offering does not: a route a quarter longer than the steps suggest
    /// is still worth a glance from the person who was there, and they can
    /// see at once whether it is the way they went.
    public static let suggestionTolerance = 0.25

    /// Up to three routes worth asking about, best first.
    ///
    /// `rides` is what the judge made of the day. A gap inside a ride is
    /// not offered a walking route however good the streets look, which
    /// matters more since the subway began to be recognised: underground
    /// the phone reports stationary or walking, so Core Motion's own
    /// account of a gap cannot be trusted to rule a train out.
    public func suggest(_ gap: Gap, witness: GapWitness,
                        rides: [TravelJudge.Stretch] = []) -> RouteSuggestion {
        if witness.touchedAVehicle {
            return .nothing("Core Motion saw a vehicle", mayDraw: false)
        }
        if rides.contains(where: { $0.travel == .riding
            && $0.start < gap.end && $0.end > gap.start }) {
            return .nothing("this stretch was a ride", mayDraw: false)
        }
        guard witness.asked else {
            return .nothing("no motion history was kept for this time")
        }

        let walked = witness.seconds(of: .walking) + witness.seconds(of: .running)
        guard walked >= min(45, witness.seconds * 0.5) else {
            return .nothing("little of this time was walking")
        }
        guard let steps = witness.steps, steps > 40 else {
            return .nothing("too few steps to place a route")
        }
        let paced = witness.metres ?? Double(steps) * 0.72
        guard paced >= gap.crow * 0.75 else {
            return .nothing("the steps do not cover the distance")
        }

        let (routes, lengths, _) = candidates(for: gap, paced: paced)
        guard !routes.isEmpty else {
            return .nothing("no walkable route joins the two ends", mayDraw: true)
        }

        let scored = zip(routes, lengths).map { route, length in
            (route: route, length: length,
             score: score(route, walked: length, gap: gap, paced: paced,
                          steps: steps, witness: witness))
        }.filter { $0.score > 0 }.sorted {
            // The same order every time, whatever the dictionary did.
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.length != $1.length { return $0.length < $1.length }
            return streets(of: $0.route).lexicographicallyPrecedes(streets(of: $1.route))
        }

        let tolerance = max(40.0, paced * Self.suggestionTolerance)
        var offered = scored.filter { abs($0.length - paced) <= tolerance }
        // Routes that are the same streets in the same order are one route
        // as far as anybody looking at them is concerned.
        var seen: [[Int32]] = []
        offered = offered.filter { candidate in
            let named = streets(of: candidate.route)
            guard !seen.contains(named) else { return false }
            seen.append(named)
            return true
        }
        guard !offered.isEmpty else {
            return .nothing("no route fits the distance walked", mayDraw: true)
        }

        let top = Array(offered.prefix(RouteGuesser.mostSuggestions))
        // No unit here. This is written where there is no way to know
        // whether the person reads miles or kilometres, and it ended up
        // under a route length shown in feet: "Route 1 of 3 · 1033 FT"
        // above "3 routes fit the 328 m the steps say". The distance is
        // handed over as `pacedMetres` instead, for the screen to put in
        // the units everything else on it uses.
        let reason = top.count == 1
            ? "one route fits what the steps say"
            : "\(top.count) routes fit what the steps say"
        return RouteSuggestion(routes: top.map { $0.route }, lengths: top.map { $0.length },
                               reason: reason, mayDraw: true, pacedMetres: paced)
    }
}

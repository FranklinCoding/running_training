import Foundation

/// Lays a walk onto the streets it was actually walked on.
///
/// Not "the nearest street to each fix". On two parallel streets twenty
/// metres apart — half of Brooklyn — nearest-point matching hops between
/// them, and a walk down one comes out as a zigzag across both. What decides
/// it is the whole walk at once: how far each fix is from a street, which way
/// the walk is heading, and whether the streets chosen for one fix and the
/// next actually join up. A route that stays on one street beats a route that
/// teleports, even when the second is nearer fix by fix.
///
/// This is a hidden Markov model solved by Viterbi, which is the standard
/// answer to that problem. Each fix has candidate places it might be; each
/// candidate has a cost from how far the fix is from it, and each step from
/// one candidate to the next has a cost from how much the walk along the
/// network differs from the walk as the crow flies. The cheapest path
/// through all of them is the route.
public struct MapMatcher: Sendable {
    public struct Configuration: Sendable {
        /// How far to look for candidate streets, before accuracy widens it.
        public var searchRadius: Double = 35
        /// The furthest it will ever look.
        public var widestSearch: Double = 90
        /// The spread of the error on a fix, before accuracy widens it. GPS
        /// in open sky is good to a few metres; this is deliberately looser,
        /// because being too sure is what makes a matcher jump streets.
        public var spread: Double = 9
        /// How much of the reported accuracy to believe. Near tall buildings
        /// the phone reports 30 m and more, and it is usually right to.
        public var trustInAccuracy: Double = 0.7
        /// The scale of the penalty for a step where the network says one
        /// distance and the crow says another, in metres.
        public var detourScale: Double = 7
        /// How much better one street has to explain the walking than its
        /// rivals, in nats, before a single fix counts as having settled
        /// the matter.
        ///
        /// Evidence this strong at one fix reads as about 73% sure, and
        /// two or three such fixes in a row take it past 90%. Smaller
        /// margins still add up — a street chosen slightly but repeatedly
        /// is a street you walked — and a street that never did better
        /// than draw level stays at a half however far it runs.
        public var clearEnough: Double = 1.0
        /// Walking, generously, in metres per second. Anything faster than
        /// this between two fixes is not walking.
        public var walkingSpeed: Double = 2.8
        /// A gap longer than this starts a new leg, never joined to the last.
        public var gapSeconds: Double = 45
        /// So does a jump further than this.
        public var gapMetres: Double = 180
        /// How far apart two legs may be, along the streets, and still be
        /// joined across the rest between them.
        public var joinAcrossRestMetres: Double = 260
        /// And how long the rest between them may be. A shop stop is
        /// minutes; two walks separated by an afternoon are two walks, and
        /// the street between them was not necessarily walked at all.
        public var restAtMost: Double = 1200
        /// A run shorter than this, sitting on a street nothing else in
        /// the walk touches, is looked at twice before it is believed.
        public var lonelyRunMetres: Double = 45
        /// How tightly the fixes behind such a run have to be bunched for
        /// it to be drift standing still rather than somebody walking.
        public var driftSpread: Double = 30
        /// And how long they have to have stayed there. Somebody walking
        /// the short side of a small block covers it in seconds; a phone
        /// milling about inside a shop does it for minutes.
        public var millingFor: Double = 120
        /// A fix this far from every street is off the network.
        public var offNetwork: Double = 32
        /// And a run of them this long is somewhere worth opening up.
        public var offNetworkSeconds: Double = 40
        /// Or this far.
        public var offNetworkMetres: Double = 35
        /// How many candidates to keep per fix. The search costs the square
        /// of this, and past about eight the extra ones are streets the walk
        /// was plainly not on.
        /// How many pieces of street to consider for each fix.
        ///
        /// Fourteen, not eight. In Midtown a fifty-five metre search finds
        /// both sidewalks of three streets and the crossings between them,
        /// which is more than eight, so the street you were actually on was
        /// being cut from the list before the matching began. Raising it
        /// moved Midtown from 51% to 58% and cost nothing anyone can feel.
        public var candidates: Int = 14
        /// Fixes closer together than this are thinned out before matching.
        ///
        /// A fix every three seconds at walking pace is one every four
        /// metres, which is far finer than the question being asked: no
        /// street in New York is four metres from the next. Thinning to ten
        /// costs nothing in which street gets chosen — the stretch covered is
        /// worked out along the street, not from the fixes — and it is most
        /// of why a year of walking can be rebuilt in minutes rather than
        /// half an hour.
        public var minimumSpacing: Double = 10

        public init() {}
    }

    /// A stretch of one edge that was walked, measured from its start.
    public struct Run: Sendable, Equatable {
        public var edge: Int32
        public var from: Double
        public var to: Double
        /// How clearly this stretch beat the other streets it could have
        /// been, from 0 to 1.
        ///
        /// Not "how many fixes landed somewhere". A walk down Sixth Avenue
        /// puts every fix on some street and would score full marks by
        /// that measure while sitting on Seventh. This is the share of the
        /// likelihood that the chosen street holds against its rivals at
        /// the fixes that made it: 1.0 where nothing else came close, 0.5
        /// where two streets explained the walking equally well. Defaults
        /// to sure, because anything building a run by hand is stating
        /// where somebody went rather than guessing at it.
        public var confidence: Double
        public init(edge: Int32, from: Double, to: Double, confidence: Double = 1) {
            self.edge = edge
            self.from = min(from, to)
            self.to = max(from, to)
            self.confidence = confidence
        }
    }

    /// One continuous piece of walking. Legs are never joined to each other:
    /// a subway ride between two of them is a hole, not a line across the
    /// river.
    public struct Leg: Sendable {
        public var runs: [Run] = []
        /// Stretches that were nowhere near a street or path — a lawn, a
        /// beach, the middle of a plaza — kept as they were recorded.
        public var openGround: [[GeoCoordinate]] = []
        public var started: Double = 0
        public var ended: Double = 0
        /// How much of the leg found a street, from 0 to 1. A low number on
        /// a leg that is not open ground means the match is guessing.
        /// Defaults to sure. The matcher always works this out and sets
        /// it; anything else building a leg by hand — a test, a preset, a
        /// route someone has stated outright — is stating the walk, not
        /// guessing at it, and a default of nought would have had the map
        /// quietly treat every one of those as a guess.
        public var confidence: Double = 1

        /// Written out rather than left to the compiler, because an
        /// empty-argument initialiser is needed too and declaring one of
        /// them takes the free memberwise one away.
        public init(runs: [Run] = [], openGround: [[GeoCoordinate]] = [],
                    started: Double = 0, ended: Double = 0, confidence: Double = 1) {
            self.runs = runs
            self.openGround = openGround
            self.started = started
            self.ended = ended
            self.confidence = confidence
        }
    }

    /// Counters for the tests that ask where the route went. Not used by
    /// the app.
    nonisolated(unsafe) public static var cuts = 0
    nonisolated(unsafe) public static var bridged = 0
    /// Runs dropped as indoor drift, and legs joined across a rest.
    nonisolated(unsafe) public static var driftDropped = 0
    nonisolated(unsafe) public static var restsJoined = 0

    public var configuration: Configuration
    private let network: StreetNetwork

    public init(network: StreetNetwork, configuration: Configuration = Configuration()) {
        self.network = network
        self.configuration = configuration
    }

    // MARK: Legs

    /// Splits a walk where it stops being one walk.
    ///
    /// A gap in time, or a jump too far to have been walked. A subway ride is
    /// both: the fixes stop at one station and start at another, minutes and
    /// kilometres away. Joining those would paint a line under the river.
    public func legs(of samples: [LocationSample]) -> [[LocationSample]] {
        let usable = samples.filter { $0.horizontalAccuracy >= 0 }
            .sorted { $0.timestamp < $1.timestamp }
        var result: [[LocationSample]] = []
        var current: [LocationSample] = []
        for sample in usable {
            if let last = current.last {
                let seconds = sample.timestamp - last.timestamp
                let metres = Geo.distance(last.coordinate, sample.coordinate)
                let tooLong = seconds > configuration.gapSeconds
                let tooFar = metres > configuration.gapMetres
                // Faster than walking, over a distance worth noticing. A
                // single wild fix is not a subway ride.
                let tooFast = seconds > 0 && metres > 60
                    && metres / seconds > configuration.walkingSpeed * 2
                if tooLong || tooFar || tooFast {
                    if current.count >= 2 { result.append(current) }
                    current = []
                }
            }
            current.append(sample)
        }
        if current.count >= 2 { result.append(current) }
        return result
    }

    // MARK: Matching

    public func match(_ samples: [LocationSample]) -> [Leg] {
        match(walks: [samples])
    }

    /// Matches several walks, keeping them apart.
    ///
    /// What separates one walk from the next is not a gap in the fixes but
    /// what happened in between: a drive, or time nothing could account
    /// for. Only the judge knows that, and it says so by handing the fixes
    /// over in groups. Pouring them into one array first threw that away —
    /// and then a rest-join could reach across a bus ride, because all it
    /// could see was two legs that happened to be near each other.
    public func match(walks: [[LocationSample]]) -> [Leg] {
        var result: [Leg] = []
        for walk in walks {
            let pieces = legs(of: walk)
            var matched: [Leg] = []
            var fixes: [[LocationSample]] = []
            for piece in pieces {
                guard let leg = match(leg: thinned(piece)) else { continue }
                matched.append(leg)
                fixes.append(piece)
            }
            for index in matched.indices {
                matched[index] = dropDriftRuns(in: matched[index], samples: fixes[index])
            }
            result.append(contentsOf: joinAcrossRests(matched))
        }
        return result
    }

    /// Joins two legs across the rest that separated them.
    ///
    /// A shop stop splits one walk into two legs, and the block between
    /// where the first ended and the second began is street that was
    /// walked and is not drawn. That is the side street left unjoined to
    /// the avenue. The join is made only when the streets themselves
    /// answer for it: there is a walkable way from one end to the other,
    /// it is short, and nobody had to move faster than walking to cover
    /// it. Where any of that fails the two legs stay apart, because a
    /// drawn line that nobody walked is worse than a gap.
    ///
    /// Nothing here can cross a real journey. Only legs from the same walk
    /// are ever considered — the caller keeps the walks apart, so a ride or
    /// a stretch of time nothing could account for is a boundary this never
    /// sees across — and within one walk the rest itself may not be longer
    /// than `restAtMost`. Distance alone was not enough: two walks hours
    /// apart from the same doorway are a few metres apart along the
    /// streets, and the time between them is time in which anything could
    /// have happened.
    private func joinAcrossRests(_ legs: [Leg]) -> [Leg] {
        guard legs.count >= 2 else { return legs }
        var result = [legs[0]]
        for index in 1..<legs.count {
            let next = legs[index]
            var previous = result[result.count - 1]
            guard let from = previous.runs.last, let to = next.runs.first else {
                result.append(next)
                continue
            }
            let apart = next.started - previous.ended
            // Long enough ago and it is not a rest in one walk, whatever
            // the streets say about the distance.
            guard apart >= 0, apart <= configuration.restAtMost else {
                result.append(next)
                continue
            }
            let joined = routeBetween(from, to, within: configuration.joinAcrossRestMetres)
            // A rest is time spent not moving, so the walking itself has to
            // fit in what is left. With no way of telling how much of the
            // gap was spent walking, the whole gap is allowed — a walk is
            // only ever joined to the next one when the distance is short.
            if let joined,
               joined.metres <= max(0, apart) * configuration.walkingSpeed {
                previous.runs.append(contentsOf: joined.runs)
                previous.ended = next.ended
                previous.openGround.append(contentsOf: next.openGround)
                previous.runs.append(contentsOf: next.runs)
                previous.confidence = min(previous.confidence, next.confidence)
                result[result.count - 1] = previous
                Self.restsJoined += 1
            } else {
                result.append(next)
            }
        }
        return result
    }

    /// Fixes that never went anywhere are the building wandering, not a
    /// walk.
    ///
    /// Standing inside a shop, a phone reports positions that drift across
    /// the road and back. The matcher explains them the only way it can, by
    /// putting them on the nearest street, and a side street nobody entered
    /// is lit a block from where its owner was standing.
    ///
    /// The fixes are what settle it, not the shape of the answer. Three
    /// things were wrong with deciding this from the runs alone: a leg made
    /// of nothing but drift has a single run and was skipped for not having
    /// a second one to compare against; anything over `lonelyRunMetres` was
    /// waved through, although ten minutes of indoor wandering easily lights
    /// more street than that, so length is now only the fallback for a run
    /// with no fixes behind it to ask; and `driftSpread` — the one number
    /// that says what drift looks like — was never read. So this now asks the fixes
    /// directly: did they cover ground, or did they mill about inside a
    /// circle no wider than the accuracy the phone claimed?
    func dropDriftRuns(in leg: Leg, samples: [LocationSample] = []) -> Leg {
        guard !leg.runs.isEmpty else { return leg }
        // The whole leg first. Fixes that stay inside a small circle and
        // finish where they started did not walk down anything, however
        // much street the matcher laid under them.
        if milledAbout(samples) {
            Self.driftDropped += leg.runs.count
            var blank = leg
            blank.runs = []
            return blank
        }

        // Gathered once. Asking "does anything else in this walk touch
        // this?" per run, by scanning the others, is quadratic, and over a
        // year of walking that showed up as minutes of matching time.
        var streets: [Int32: Int] = [:]
        var nodes: [Int32: Int] = [:]
        for run in leg.runs {
            streets[network.street(of: run.edge), default: 0] += 1
            let e = network.edges[Int(run.edge)]
            nodes[e.from, default: 0] += 1
            nodes[e.to, default: 0] += 1
        }

        var kept: [Run] = []
        for (index, run) in leg.runs.enumerated() {
            let e = network.edges[Int(run.edge)]
            // Its own entries are discounted: one run contributes its street
            // once and each of its two nodes once. Something the walk
            // reached from a junction it was on is part of the walk.
            let sharesAStreet = (streets[network.street(of: run.edge)] ?? 0) > 1
            let sharesANode = (nodes[e.from] ?? 0) > 1 || (nodes[e.to] ?? 0) > 1
            if sharesAStreet || sharesANode {
                kept.append(run)
                continue
            }
            // Touching nothing else is suspicious, not damning. A short
            // walk down a side street and a stand inside the shop on the
            // corner look identical from the runs; what tells them apart is
            // whether the fixes under this stretch moved.
            //
            // The stretches on either side of it in the walk: whatever the
            // matcher thought somebody was on just before and just after.
            let neighbours = [index > 0 ? leg.runs[index - 1].edge : nil,
                              index + 1 < leg.runs.count ? leg.runs[index + 1].edge : nil]
                .compactMap { $0 }.filter { $0 != run.edge }
            guard !samples.isEmpty else {
                // Nothing to ask — a run somebody stated by hand. Length is
                // all that is left, which is the answer this used to give
                // for everything. `from` and `to` are metres along the
                // edge, not fractions.
                if abs(run.to - run.from) > configuration.lonelyRunMetres {
                    kept.append(run)
                }
                continue
            }
            if milledAbout(fixesUnder(run, rather: neighbours, in: samples)) { continue }
            kept.append(run)
        }
        guard kept.count < leg.runs.count else { return leg }
        Self.driftDropped += leg.runs.count - kept.count
        var trimmed = leg
        trimmed.runs = kept
        return trimmed
    }

    /// Whether a handful of fixes milled about rather than going anywhere.
    ///
    /// Three things have to hold, and the third is what tells drift from a
    /// short walk. They have to be bunched — no fix further from the middle
    /// of them than `driftSpread`, or than the accuracy the phone itself
    /// claimed, whichever is larger, because a phone reporting fifty metres
    /// of doubt and wandering forty is not evidence of forty metres of
    /// walking. They have to finish about where they began. And they have
    /// to have taken their time about it.
    ///
    /// That last test is what the first attempt got wrong. It compared the
    /// distance travelled with the distance covered, on the reasoning that
    /// drift doubles back and a walk does not — and GPS noise doubles back
    /// too. Five fixes of ordinary six-metre wobble along a twenty-metre
    /// side street travel fifty metres to cover twenty, so the shortest
    /// sides of a small block all came out as drift, which is the opposite
    /// mistake and the worse one. How long it took is not noisy: a short
    /// side takes a quarter of a minute, and a stand inside a shop takes
    /// minutes.
    ///
    /// Without a test of this kind a genuinely short walk — one side of a
    /// small block, a few tens of metres corner to corner — is
    /// indistinguishable from drift.
    private func milledAbout(_ samples: [LocationSample]) -> Bool {
        guard samples.count >= 3, let first = samples.first, let last = samples.last
        else { return false }
        guard last.timestamp - first.timestamp >= configuration.millingFor else { return false }
        let middle = GeoCoordinate(
            latitude: samples.reduce(0) { $0 + $1.latitude } / Double(samples.count),
            longitude: samples.reduce(0) { $0 + $1.longitude } / Double(samples.count))
        let claimed = samples.map(\.horizontalAccuracy).filter { $0 >= 0 }.sorted()
        let typical = claimed.isEmpty ? 0 : claimed[claimed.count / 2]
        let allowed = max(configuration.driftSpread, typical)
        let spread = samples.map { Geo.distance(middle, $0.coordinate) }.max() ?? 0
        guard spread <= allowed else { return false }
        return Geo.distance(first.coordinate, last.coordinate) <= allowed
    }

    /// The fixes lying under one run rather than under the walk beside it.
    ///
    /// Nearness alone picked up the walk as well: two city streets can be
    /// fifty metres apart, so every fix on the street somebody really
    /// walked is also "near" the one across the road, and a cluster
    /// measured over both looks like travel. So a fix counts for this run
    /// only if this run explains it better than the stretches either side
    /// of it do.
    ///
    /// Only ever asked about the few runs that already look lonely, so the
    /// scan is cheap: a leg of a thousand runs does this for the two or
    /// three of them that touch nothing else, against at most two rivals.
    private func fixesUnder(_ run: Run, rather neighbours: [Int32],
                            in samples: [LocationSample]) -> [LocationSample] {
        let reach = configuration.driftSpread * 2
        return samples.filter { sample in
            let here = network.closest(on: run.edge, to: sample.coordinate).distance
            guard here <= reach else { return false }
            return neighbours.allSatisfy {
                here <= network.closest(on: $0, to: sample.coordinate).distance
            }
        }
    }

    /// Drops fixes that say nothing the one before them did not.
    ///
    /// Keeps the first and last of every leg, and anything where the phone
    /// was unusually sure of itself, because an accurate fix is worth more
    /// than a near one.
    func thinned(_ samples: [LocationSample]) -> [LocationSample] {
        guard configuration.minimumSpacing > 0, samples.count > 2 else { return samples }
        var result = [samples[0]]
        for sample in samples.dropFirst().dropLast() {
            let last = result[result.count - 1]
            let moved = Geo.distance(last.coordinate, sample.coordinate)
            let better = sample.horizontalAccuracy < last.horizontalAccuracy - 8
            if moved >= configuration.minimumSpacing || better { result.append(sample) }
        }
        result.append(samples[samples.count - 1])
        return result
    }

    /// One leg, start to finish.
    func match(leg samples: [LocationSample]) -> Leg? {
        guard samples.count >= 2 else { return nil }
        var leg = Leg()
        leg.started = samples[0].timestamp
        leg.ended = samples[samples.count - 1].timestamp

        // Which fixes are nowhere near anything. Worked out first, because a
        // walk across a lawn should not drag the streets at either end out of
        // shape trying to explain it.
        let strays = offNetwork(samples)

        var matchedFixes = 0
        var index = 0
        while index < samples.count {
            if strays[index] {
                var end = index
                while end < samples.count, strays[end] { end += 1 }
                let stretch = Array(samples[index..<end])
                // Only a stretch that lasted, or went somewhere. One wild fix
                // behind a tower block is not a field.
                let seconds = (stretch.last?.timestamp ?? 0) - (stretch.first?.timestamp ?? 0)
                let metres = pathLength(stretch)
                if stretch.count >= 3,
                   seconds >= configuration.offNetworkSeconds || metres >= configuration.offNetworkMetres {
                    leg.openGround.append(stretch.map(\.coordinate))
                } 
                index = end
                continue
            }
            var end = index
            while end < samples.count, !strays[end] { end += 1 }
            let stretch = Array(samples[index..<end])
            if stretch.count >= 2 {
                let (runs, matched, explained) = viterbi(stretch)
                leg.runs.append(contentsOf: runs)
                matchedFixes += matched
                // Fixes near a street that still could not be explained as
                // a route along one. Rather than force them onto a street
                // they were not on, they are kept as they were recorded —
                // but only they. Opening the whole stretch because a few
                // fixes in the middle of it went unexplained painted a
                // twenty-six metre blob along every street that had one
                // bad moment, which is what put the bumps beside Flatbush
                // Avenue.
                leg.openGround.append(contentsOf:
                    Self.unexplainedRuns(of: stretch, explained: explained))
            }
            index = end
        }
        leg.confidence = samples.isEmpty ? 0 : Double(matchedFixes) / Double(samples.count)
        return leg.runs.isEmpty && leg.openGround.isEmpty ? nil : leg
    }

    /// Fixes that are too far from every street and path to be on one.
    private func offNetwork(_ samples: [LocationSample]) -> [Bool] {
        samples.map { sample in
            let radius = searchRadius(for: sample)
            var best = Double.greatestFiniteMagnitude
            for edge in network.edges(near: sample.coordinate, radius: radius) {
                best = min(best, network.closest(on: edge, to: sample.coordinate).distance)
                if best < configuration.offNetwork { break }
            }
            // The phone's own uncertainty is part of the judgement: a fix good
            // to 5 m that is 40 m from every path really is off the path, and
            // one good to 40 m is not evidence of anything.
            let allowance = configuration.offNetwork
                + max(0, sample.horizontalAccuracy - 10) * configuration.trustInAccuracy
            return best > allowance
        }
    }

    private func searchRadius(for sample: LocationSample) -> Double {
        min(configuration.widestSearch,
            max(configuration.searchRadius,
                sample.horizontalAccuracy * 2.5))
    }

    private func pathLength(_ samples: [LocationSample]) -> Double {
        guard samples.count > 1 else { return 0 }
        var total = 0.0
        for index in 1..<samples.count {
            total += Geo.distance(samples[index - 1].coordinate, samples[index].coordinate)
        }
        return total
    }

    // MARK: The model

    /// Joins up the cuts the matcher left inside one walk.
    ///
    /// When a step cannot be explained the route is cut and picked up again
    /// on the far side, which is right: one bad fix should cost one fix,
    /// not the walk. But the stretch between the two sides is street that
    /// was walked, and leaving it out is most of what "we found 82% of the
    /// route" meant — the walking was found, the holes between the pieces
    /// were not.
    ///
    /// A cut is only joined when the two sides are plainly the same walk:
    /// there is a way along the streets from one to the other, it is short,
    /// and it is no longer than someone could have walked in the time. A
    /// subway ride never gets here — the walk was already split into legs
    /// at every gap in time and every jump too far to have been walked, so
    /// by the time this runs the far side of a train journey is a
    /// different leg entirely and these two never meet.
    private func bridges(between segments: [(first: Candidate, last: Candidate,
                                             from: Int, to: Int)],
                         in samples: [LocationSample],
                         clarity: [Double]) -> [Run] {
        Self.cuts += max(0, segments.count - 1)
        guard segments.count >= 2 else { return [] }
        // Built back to front by `close`, so put them in walking order.
        let ordered = segments.sorted { $0.from < $1.from }
        var filled: [Run] = []
        for (before, after) in zip(ordered, ordered.dropFirst()) {
            guard before.to < samples.count, after.from < samples.count else { continue }
            let seconds = samples[after.from].timestamp - samples[before.to].timestamp
            guard seconds >= 0, seconds <= configuration.gapSeconds else { continue }
            let crow = Geo.distance(before.last.position, after.first.position)
            guard crow <= configuration.gapMetres else { continue }
            // How far someone could have walked in that time, generously,
            // plus what the two fixes were unsure of.
            let slack = max(0, samples[before.to].horizontalAccuracy)
                + max(0, samples[after.from].horizontalAccuracy)
            let could = configuration.walkingSpeed * 2.5 * max(seconds, 1) + slack + 30
            let found = paths(from: before.last, to: [after.first], within: min(could, 400))
            guard let first = found.first, let (metres, path) = first.1 else { continue }
            guard metres <= could else { continue }
            // A way round three times longer than the gap is not the way
            // that was taken; it is two places that happen to be near each
            // other, and joining them would paint a street nobody walked.
            guard metres <= max(60, crow * 3) else { continue }
            Self.bridged += 1
            // A bridge is an inference, and it is worth no more than the
            // two fixes it reasons from.
            let atStart = before.to < clarity.count ? clarity[before.to] : 1
            let atEnd = after.from < clarity.count ? clarity[after.from] : 1
            let sure = min(atStart, atEnd)
            filled.append(contentsOf: stretches(from: before.last, to: after.first,
                                                via: path, confidence: sure))
        }
        return filled
    }

    /// The pieces of a stretch that the match could not account for, each
    /// long enough to be worth drawing.
    ///
    /// A fix on either side is included where there is one, so a gap of
    /// three fixes is drawn as the line through five and joins up with the
    /// walking at both ends instead of floating beside it.
    static func unexplainedRuns(of samples: [LocationSample],
                                explained: [Bool]) -> [[GeoCoordinate]] {
        var pieces: [[GeoCoordinate]] = []
        var index = 0
        while index < samples.count {
            guard index < explained.count, !explained[index] else {
                index += 1
                continue
            }
            var end = index
            while end < samples.count, end < explained.count, !explained[end] { end += 1 }
            let first = max(0, index - 1)
            let last = min(samples.count, end + 1)
            if last - first >= 3 {
                pieces.append(samples[first..<last].map(\.coordinate))
            }
            index = end + 1
        }
        return pieces
    }

    private struct Candidate {
        var edge: Int32
        var along: Double
        var distance: Double
        var position: GeoCoordinate
    }

    /// Where a run's far end sits, as something a route can be grown from.
    private func endOfRun(_ run: Run, atStart: Bool) -> Candidate {
        let along = atStart ? run.from : run.to
        let position = Self.pointAlong(network.points(of: run.edge), metres: along)
        return Candidate(edge: run.edge, along: along, distance: 0, position: position)
    }

    /// A point a given number of metres along a line. Positions along an
    /// edge are metres throughout this file, as `closest(on:to:)` returns
    /// them, and never fractions.
    static func pointAlong(_ points: [GeoCoordinate], metres: Double) -> GeoCoordinate {
        guard let first = points.first, let last = points.last else {
            return GeoCoordinate(latitude: 0, longitude: 0)
        }
        guard points.count > 1 else { return first }
        var wanted = max(0, metres)
        for (a, b) in zip(points, points.dropFirst()) {
            let piece = Geo.distance(a, b)
            if wanted <= piece {
                let share = piece > 0 ? wanted / piece : 0
                return GeoCoordinate(latitude: a.latitude + (b.latitude - a.latitude) * share,
                                     longitude: a.longitude + (b.longitude - a.longitude) * share)
            }
            wanted -= piece
        }
        return last
    }

    /// The walkable way from the end of one leg to the start of the next,
    /// if there is a short one.
    private func routeBetween(_ from: Run, _ to: Run,
                              within limit: Double) -> (metres: Double, runs: [Run])? {
        let tail = endOfRun(from, atStart: false)
        let head = endOfRun(to, atStart: true)
        let crow = Geo.distance(tail.position, head.position)
        guard crow <= limit else { return nil }
        let found = paths(from: tail, to: [head], within: limit)
        guard let first = found.first, let (metres, path) = first.1 else { return nil }
        guard metres <= limit else { return nil }
        // A way round several times longer than the straight line is not the
        // way that was taken: it is two places that happen to be near each
        // other, and drawing it would paint streets nobody walked.
        guard metres <= max(80, crow * 2.5) else { return nil }
        // A bridge across a rest is reasoned from two fixes, not walked
        // over, and it is drawn as the inference it is.
        return (metres, stretches(from: tail, to: head, via: path, confidence: 0.6))
    }

    /// The cheapest route through every fix's candidates.
    ///
    /// Returns the stretches covered and how many fixes were explained. A walk
    /// is not all or nothing: if one step cannot be joined up — a tunnel, a
    /// stretch of fence that OpenStreetMap has as a gap, a wild fix — the
    /// route is cut there and picked up again on the far side, rather than
    /// the whole walk being thrown away. A walk of a thousand fixes should not
    /// turn into nothing because of one of them.
    private func viterbi(_ samples: [LocationSample])
        -> (runs: [Run], matched: Int, explained: [Bool]) {
        var runs: [Run] = []
        var matched = 0
        /// Which fixes ended up on a route. The ones left over are what
        /// the match could not account for, and only those become open
        /// ground: a stretch where three fixes in two hundred went astray
        /// is two hundred fixes' worth of street and three fixes' worth of
        /// something else, not a two-hundred-fix blob beside the street.
        var explained = [Bool](repeating: false, count: samples.count)
        /// How clearly each fix picked its street, by absolute index.
        var clarityAt = [Double](repeating: 0, count: samples.count)

        var segmentStart = 0
        /// Where each stretch of successfully matched walking began and
        /// ended, so the cuts between them can be looked at afterwards.
        var segments: [(first: Candidate, last: Candidate, from: Int, to: Int)] = []
        var layers: [[Candidate]] = []
        var cost: [Double] = []
        /// Every layer's scores, not just the latest, because how clearly
        /// a fix chose its street can only be seen beside what it turned
        /// down at that moment.
        var costs: [[Double]] = []
        var back: [[Int]] = []
        var route: [[[Int32]]] = []

        /// How much better each street explained one fix than the best
        /// street that is not it, in nats, by step.
        ///
        /// Candidates are grouped by street first — the two sides of an
        /// avenue, and a sidewalk and its roadway, are not rivals — so
        /// this asks only the question worth asking: could this fix have
        /// been on a *different* street? A margin near zero means two
        /// streets explained it equally well.
        var margins: [[Int32: Double]] = []

        func marginsOf(_ found: [Candidate], _ sample: LocationSample) -> [Int32: Double] {
            var best: [Int32: Double] = [:]
            for candidate in found {
                let street = network.street(of: candidate.edge)
                let score = emission(candidate, sample)
                if let already = best[street] { best[street] = max(already, score) }
                else { best[street] = score }
            }
            // Nothing else within reach at all is strong evidence, not
            // faint evidence: there was no other street to be on.
            guard best.count > 1 else {
                return best.mapValues { _ in configuration.clearEnough * 2 }
            }
            var margin: [Int32: Double] = [:]
            for (street, score) in best {
                let rival = best.filter { $0.key != street }.values.max() ?? -.infinity
                margin[street] = score - rival
            }
            return margin
        }

        /// How much better the best route along one street is than the
        /// best route along any other, at one fix, in nats.
        func routeMargin(step: Int, street: Int32) -> Double {
            guard step < costs.count, step < layers.count else { return 0 }
            var mine = -Double.greatestFiniteMagnitude
            var theirs = -Double.greatestFiniteMagnitude
            for (index, candidate) in layers[step].enumerated() {
                let score = costs[step][index]
                guard score > -.greatestFiniteMagnitude else { continue }
                if network.street(of: candidate.edge) == street { mine = max(mine, score) }
                else { theirs = max(theirs, score) }
            }
            guard mine > -.greatestFiniteMagnitude else { return 0 }
            // Nothing else was in reach: there was no other street to be
            // on, which is as clear as it gets.
            guard theirs > -.greatestFiniteMagnitude else { return configuration.clearEnough * 4 }
            return min(mine - theirs, configuration.clearEnough * 8)
        }

        /// Turns the evidence gathered along a walk into a confidence.
        ///
        /// Evidence adds up: a street picked out clearly once is probably
        /// right, and a street picked out slightly but repeatedly, fix
        /// after fix, becomes certain — which is what "until the walk
        /// makes it clear" means. A street that only ever drew level with
        /// its neighbour never gets past a half however long it goes on.
        func sureness(_ nats: Double) -> Double {
            1 / (1 + exp(-nats / configuration.clearEnough))
        }

        /// Walks the best path back through what has been built so far.
        func close() {
            guard layers.count >= 2,
                  let endIndex = cost.indices.max(by: { cost[$0] < cost[$1] }),
                  cost[endIndex] > -.greatestFiniteMagnitude else { return }
            let endCandidate = layers[layers.count - 1][endIndex]
            var at = endIndex
            var step = layers.count - 1
            var found = 0
            // Built as we walk back, then applied: a run's confidence is
            // everything the whole segment had to say about its street,
            // not what one fix happened to think.
            var evidence: [Int32: Double] = [:]
            var nearness: [Int32: Double] = [:]
            // Each run remembers the street the fix at its step was put
            // on. Most runs are edges the route passed straight through
            // between two fixes and were never candidates themselves, so
            // asking what the evidence says about *their* street would
            // find nothing at all and call every one of them a coin toss.
            // A stretch walked through is as sure as the step that walked
            // it.
            var made: [(street: Int32, run: Run)] = []
            while step > 0 {
                let previous = back[step][at]
                guard previous >= 0 else { break }
                let chosen = layers[step][at]
                let street = network.street(of: chosen.edge)
                // How far ahead this street's best route is of the best
                // route along any other street, given everything the walk
                // has shown so far. Viterbi's running score already has
                // the adding-up in it — each step carries the whole route
                // behind it — so this is the evidence, not a term in it.
                evidence[street] = max(evidence[street] ?? 0, routeMargin(step: step,
                                                                         street: street))
                // And separately, how often the fixes themselves came out
                // in favour of this street. A wrong street can carry a
                // coherent route — in Midtown "I was on Seventh all
                // along" explains the walking almost as well as Sixth
                // does — but it rarely also stays the nearest street fix
                // after fix. A stretch is lit only when both agree.
                if step < margins.count, let nats = margins[step][street] {
                    nearness[street, default: 0] += min(nats, configuration.clearEnough * 4)
                }
                for run in stretches(from: layers[step - 1][previous], to: chosen,
                                     via: route[step][at]) {
                    made.append((street, run))
                }
                explained[segmentStart + step] = true
                at = previous
                step -= 1
                found += 1
            }
            for (street, var run) in made {
                let own = network.street(of: run.edge)
                // Two kinds of evidence, added together: how far ahead
                // the chosen route is of the best route along anything
                // else, and how consistently the fixes themselves came
                // out nearest this street. A wrong street often has one
                // of them — in Midtown "I was on Seventh all along" is a
                // perfectly coherent route, and a walk beside a park can
                // hug a path it never set foot on — and rarely has both.
                //
                // Taking the lower of the two instead buys about two more
                // points of Midtown precision for five of recall, which
                // is a poor trade: what the stricter rule holds back is
                // not wrong, it is walking that gets drawn as haze.
                let route = max(evidence[street] ?? 0, evidence[own] ?? 0)
                let near = max(nearness[street] ?? 0, nearness[own] ?? 0)
                run.confidence = sureness(route + near)
                runs.append(run)
            }
            for position in segmentStart...(segmentStart + layers.count - 1)
            where position < clarityAt.count {
                clarityAt[position] = sureness(evidence.values.max() ?? 0)
            }
            if found > 0 {
                explained[segmentStart + step] = true
                matched += found + 1
                segments.append((first: layers[step][at], last: endCandidate,
                                 from: segmentStart + step,
                                 to: segmentStart + layers.count - 1))
            }
        }

        func restart(at index: Int) {
            close()
            segmentStart = index
            layers = []
            cost = []
            costs = []
            margins = []
            back = []
            route = []
        }

        var index = 0
        while index < samples.count {
            let found = candidates(for: samples[index])
            if found.isEmpty {
                // Nowhere to put this fix. Cut here.
                restart(at: index + 1)
                index += 1
                continue
            }
            if layers.isEmpty {
                layers = [found]
                cost = found.map { emission($0, samples[index]) }
                costs = [cost]
                margins = [marginsOf(found, samples[index])]
                back = [[]]
                route = [found.map { _ in [] }]
                index += 1
                continue
            }

            let step = layers.count
            let previousSample = samples[index - 1]
            let sample = samples[index]
            let previousLayer = layers[step - 1]
            let crow = Geo.distance(previousSample.coordinate, sample.coordinate)
            let seconds = max(1, sample.timestamp - previousSample.timestamp)
            // What the pair of fixes could be hiding between them. Two fixes
            // good to twenty-five metres each, three seconds apart, can look
            // fifty metres apart while the walker took two steps — so the
            // limit on how far it is possible to have walked has to allow for
            // what the phone was unsure of.
            let slack = (max(0, previousSample.horizontalAccuracy) + max(0, sample.horizontalAccuracy)) * 1.5
            let couldHaveWalked = configuration.walkingSpeed * 2.5 * seconds + slack + 30
            let furthest = min(1_500.0, max(80, crow * 3 + slack + 80))

            var nextCost = [Double](repeating: -.greatestFiniteMagnitude, count: found.count)
            var nextBack = [Int](repeating: -1, count: found.count)
            var nextRoute = [[Int32]](repeating: [], count: found.count)

            for (fromIndex, from) in previousLayer.enumerated() {
                guard cost[fromIndex] > -.greatestFiniteMagnitude else { continue }
                for (toIndex, reached) in paths(from: from, to: found, within: furthest) {
                    guard let (networkMetres, path) = reached else { continue }
                    guard networkMetres <= couldHaveWalked else { continue }
                    let detour = abs(networkMetres - crow)
                    let score = cost[fromIndex]
                        + emission(found[toIndex], sample)
                        - detour / configuration.detourScale
                    if score > nextCost[toIndex] {
                        nextCost[toIndex] = score
                        nextBack[toIndex] = fromIndex
                        nextRoute[toIndex] = path
                    }
                }
            }

            if nextCost.allSatisfy({ $0 == -.greatestFiniteMagnitude }) {
                // Nothing joined up. Close what we have and begin again here,
                // so one impossible step costs one step.
                restart(at: index)
                continue
            }

            layers.append(found)
            cost = nextCost
            costs.append(nextCost)
            margins.append(marginsOf(found, sample))
            back.append(nextBack)
            route.append(nextRoute)
            index += 1
        }
        close()
        for bridge in bridges(between: segments, in: samples, clarity: clarityAt) {
            runs.append(bridge)
        }
        return (runs, min(matched, samples.count), explained)
    }

    /// How well a candidate explains a fix, as a log likelihood.
    private func emission(_ candidate: Candidate, _ sample: LocationSample) -> Double {
        let kind = network.edges[Int(candidate.edge)].kind
        // Tall buildings: the phone's own uncertainty widens the bell curve,
        // so a fix it is unsure of pulls the route around much less.
        let spread = configuration.spread
            + max(0, sample.horizontalAccuracy - 8) * configuration.trustInAccuracy
            + kind.matchTolerance * 0.25
        let z = candidate.distance / spread
        var score = -0.5 * z * z
        // A fix that knows which way it was going says a lot: on two parallel
        // streets, direction is often the only thing that tells them apart.
        if sample.course >= 0, sample.speed > 0.4 {
            let points = network.points(of: candidate.edge)
            if points.count >= 2 {
                let heading = sample.course * .pi / 180
                let along = atan2(
                    (points[points.count - 1].longitude - points[0].longitude) * StreetNetwork.longitudeScale,
                    points[points.count - 1].latitude - points[0].latitude)
                var difference = abs(heading - along).truncatingRemainder(dividingBy: .pi * 2)
                if difference > .pi { difference = .pi * 2 - difference }
                // Either way along the street is the same street.
                difference = min(difference, .pi - difference)
                score -= difference * 1.6
            }
        }
        return score
    }

    private func candidates(for sample: LocationSample) -> [Candidate] {
        let radius = searchRadius(for: sample)
        var found: [Candidate] = []
        for edge in network.edges(near: sample.coordinate, radius: radius) {
            let (distance, along) = network.closest(on: edge, to: sample.coordinate)
            guard distance <= radius else { continue }
            found.append(Candidate(edge: edge, along: along, distance: distance,
                                   position: position(on: edge, along: along)))
        }
        // Nearest first, and where two are the same distance — the two
        // halves of a path meeting at the point a fix landed on — by
        // edge, so the order does not depend on how the candidates were
        // found. The indexed search and the plain scan hand them over in
        // different orders, and a tie settled by that is a walk that
        // snaps one way with a cache and the other way without one.
        found.sort { $0.distance != $1.distance ? $0.distance < $1.distance : $0.edge < $1.edge }
        // One candidate per edge already; keeping the nearest handful is
        // enough, and the cost of the search is quadratic in this number.
        return Array(found.prefix(configuration.candidates))
    }

    private func position(on edge: Int32, along: Double) -> GeoCoordinate {
        let points = network.points(of: edge)
        guard points.count >= 2 else { return points.first ?? GeoCoordinate(latitude: 0, longitude: 0) }
        var travelled = 0.0
        for step in 1..<points.count {
            let segment = StreetNetwork.metres(points[step - 1], points[step])
            if travelled + segment >= along {
                let fraction = segment > 0 ? (along - travelled) / segment : 0
                return Geo.interpolate(points[step - 1], points[step], fraction: fraction)
            }
            travelled += segment
        }
        return points[points.count - 1]
    }

    // MARK: Walking the graph

    /// The shortest way along the network from one candidate to each of a
    /// layer's candidates, and the edges it goes through.
    ///
    /// One Dijkstra per source rather than one per pair, stopped as soon as it
    /// is further than any answer could be worth.
    private func paths(from: Candidate, to layer: [Candidate],
                       within limit: Double) -> [(Int, (Double, [Int32])?)] {
        var wanted: [Int32: [Int]] = [:]
        for (index, candidate) in layer.enumerated() {
            wanted[candidate.edge, default: []].append(index)
        }
        var answers = [(Int, (Double, [Int32])?)]()
        answers.reserveCapacity(layer.count)
        var direct: [Int: (Double, [Int32])] = [:]

        // Staying on the same edge needs no search at all.
        var remaining = wanted
        if let sameEdge = remaining.removeValue(forKey: from.edge) {
            for index in sameEdge {
                answers.append((index, (abs(layer[index].along - from.along), [from.edge])))
            }
        }
        guard !remaining.isEmpty else { return answers }

        let edge = network.edges[Int(from.edge)]

        // Stepping onto an edge that touches this one needs no search either,
        // and between two fixes a few metres apart it is nearly always what
        // happened. Doing these directly is most of the speed.
        let fromStart = from.along
        let fromEnd = max(0, edge.length - from.along)
        for end in [edge.from, edge.to] {
            let toEnd = end == edge.from ? fromStart : fromEnd
            for next in network.outgoing(end) {
                guard let indices = remaining[next] else { continue }
                let e = network.edges[Int(next)]
                let entersAtStart = e.from == end
                for index in indices {
                    let along = layer[index].along
                    let total = toEnd + (entersAtStart ? along : e.length - along)
                    guard total <= limit else { continue }
                    if let existing = direct[index], existing.0 <= total { continue }
                    direct[index] = (total, [from.edge, next])
                }
            }
        }
        for (index, found) in direct where remaining[layer[index].edge] != nil {
            answers.append((index, found))
        }
        remaining = remaining.filter { key, indices in
            indices.contains { direct[$0] == nil }
        }
        guard !remaining.isEmpty else { return answers }
        // Leaving the edge means reaching one of its ends first.
        var frontier = Heap()
        frontier.push(node: edge.from, cost: fromStart, path: [from.edge])
        frontier.push(node: edge.to, cost: fromEnd, path: [from.edge])
        var best: [Int32: Double] = [:]
        var found: [Int: (Double, [Int32])] = direct
        var visits = 0
        var stillWanted = remaining.values.reduce(0) { $0 + $1.count }

        while let (node, cost, path) = frontier.pop(), visits < 2_500, stillWanted > 0 {
            visits += 1
            if cost > limit { break }
            if let known = best[node], known <= cost { continue }
            best[node] = cost

            for next in network.outgoing(node) {
                let e = network.edges[Int(next)]
                // Reaching a wanted edge: the cost is the walk to its near end
                // plus the walk along it.
                if let indices = remaining[next] {
                    let entersAtStart = e.from == node
                    for index in indices {
                        let along = layer[index].along
                        let extra = entersAtStart ? along : e.length - along
                        let total = cost + extra
                        if total <= limit, found[index] == nil || total < found[index]!.0 {
                            if found[index] == nil { stillWanted -= 1 }
                            found[index] = (total, path + [next])
                        }
                    }
                }
                let far = network.other(next, from: node)
                let total = cost + e.length
                if total <= limit, (best[far] ?? .greatestFiniteMagnitude) > total {
                    frontier.push(node: far, cost: total, path: path + [next])
                }
            }
        }

        for index in remaining.values.flatMap({ $0 }) where direct[index] == nil {
            answers.append((index, found[index]))
        }
        return answers
    }

    /// A plain binary heap. The search pops the cheapest node thousands of
    /// times per walk, and finding it by scanning the list was most of what
    /// the matcher spent its time on.
    private struct Heap {
        private var items: [(node: Int32, cost: Double, path: [Int32])] = []

        mutating func push(node: Int32, cost: Double, path: [Int32]) {
            items.append((node, cost, path))
            var child = items.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                guard items[child].cost < items[parent].cost else { break }
                items.swapAt(child, parent)
                child = parent
            }
        }

        mutating func pop() -> (node: Int32, cost: Double, path: [Int32])? {
            guard !items.isEmpty else { return nil }
            items.swapAt(0, items.count - 1)
            let smallest = items.removeLast()
            var parent = 0
            while true {
                let left = parent * 2 + 1, right = left + 1
                var smallestIndex = parent
                if left < items.count, items[left].cost < items[smallestIndex].cost { smallestIndex = left }
                if right < items.count, items[right].cost < items[smallestIndex].cost { smallestIndex = right }
                guard smallestIndex != parent else { break }
                items.swapAt(parent, smallestIndex)
                parent = smallestIndex
            }
            return smallest
        }
    }

    /// Which stretches of which edges a step covered.
    private func stretches(from: Candidate, to: Candidate, via path: [Int32],
                           confidence: Double = 1) -> [Run] {
        guard !path.isEmpty else { return [] }
        if path.count == 1 {
            return [Run(edge: from.edge, from: from.along, to: to.along,
                        confidence: confidence)]
        }
        var runs: [Run] = []
        for (position, edge) in path.enumerated() {
            let e = network.edges[Int(edge)]
            if position == 0 {
                // From where we were to whichever end we left by. Which end is
                // the one the next edge shares.
                let next = network.edges[Int(path[1])]
                let shared = (next.from == e.to || next.to == e.to) ? e.length : 0
                runs.append(Run(edge: edge, from: from.along, to: shared,
                                confidence: confidence))
            } else if position == path.count - 1 {
                let previous = network.edges[Int(path[position - 1])]
                let entered = (previous.from == e.from || previous.to == e.from) ? 0 : e.length
                runs.append(Run(edge: edge, from: entered, to: to.along,
                                confidence: confidence))
            } else {
                runs.append(Run(edge: edge, from: 0, to: e.length,
                                confidence: confidence))
            }
        }
        return runs
    }
}

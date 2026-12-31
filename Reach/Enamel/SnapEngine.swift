import Foundation
import ReachCore
import os

/// Owns the snapping: the street map, the cache, and the walk in progress.
///
/// An actor, so none of it is on the main thread and none of it needs a
/// lock. It is also the reason there is one `SnappedStore` and not a new
/// one every four seconds: the store is what knows which fixes it has
/// already seen and which legs are still provisional, and a store built
/// afresh each time knows neither. Rebuilding it meant reading the cache
/// off disk, decoding it and matching the whole walk again on every tick,
/// to arrive at the answer already on screen.
actor SnapEngine {
    private static let log = Logger(subsystem: "com.reach.map", category: "snap")

    /// Which data the store in hand was built from. Test mode swaps the
    /// whole history, so a store is only good for the dataset it was made
    /// for.
    private var dataset: String?
    private var store: SnappedStore?
    /// The last answer handed out, so "nothing has changed" can be
    /// answered with it rather than with nothing.
    private var shown: SnappedWalking?

    /// Works out a route for each gap, while the network is already
    /// mapped here.
    ///
    /// It lives in this file rather than with the rest of the gap code
    /// because this is where the street network's lifetime is managed:
    /// loading it anywhere else is how an app that is supposed to have
    /// given its memory back ends up holding the whole city again. Only
    /// values cross the boundary — the storing happens on the main actor,
    /// where SwiftData is.
    /// How many of the last run's fixes were left out as riding. Shown in
    /// Settings, because a map that quietly drops half a day's fixes owes
    /// an explanation.
    private(set) var leftOutAsRiding = 0
    /// Set when the activity history answers for a time already matched,
    /// so that time can be judged again. See `walking`.
    private var reconsiderFrom: Date?

    /// Asked to stop, from outside the actor.
    ///
    /// `release()` already tells a run in flight to abandon its work, by
    /// bumping the generation it checks against. The trouble was that
    /// saying so meant entering the actor — and the run that needs telling
    /// is the one occupying it. Matching a walk is a long piece of straight
    /// synchronous work, so leaving the app queued behind it: measured in
    /// the simulator, giving the map back took between half a second and
    /// nine, all of it waiting to get a word in, when the whole purpose of
    /// that code is to hand forty-three megabytes back before iOS goes
    /// looking for something to close.
    ///
    /// This flag is set without entering the actor, so it arrives at once,
    /// and the run reads it at every point it already checks the
    /// generation. A plain lock, because it is read a handful of times a
    /// run and written once when somebody leaves the app.
    private static let gate = NSLock()
    nonisolated(unsafe) private static var standingDown = false
    /// Which departure we are on. The release that a departure asks for may
    /// arrive long after it, because it has to wait its turn at the actor,
    /// and by then somebody may have come back and be looking at the map.
    /// Counting the departures is how a late release recognises that it is
    /// answering a question nobody is asking any more.
    nonisolated(unsafe) private static var exits = 0

    /// Tells whatever is running to stop. Returns immediately, and returns
    /// which departure this is, to be handed back to `release(onExit:)`.
    @discardableResult
    nonisolated static func standDown() -> Int {
        gate.withLock { standingDown = true; exits &+= 1; return exits }
    }
    /// The app is back on screen. Only this clears the flag: a run that was
    /// already queued when somebody left must not clear it by starting.
    nonisolated static func cameBack() { gate.withLock { standingDown = false } }
    nonisolated static var isStandingDown: Bool { gate.withLock { standingDown } }
    nonisolated static func stillAway(onExit exit: Int) -> Bool {
        gate.withLock { standingDown && exits == exit }
    }

    /// Asks for a stretch of already-settled time to be judged again.
    ///
    /// An actor's own method, not a property anybody may reach in and set.
    /// Writing to it from the main actor compiled — with a warning, under
    /// the older language mode — and did the write without ever hopping
    /// onto this actor, which is a data race against a snapping run reading
    /// it. Set through here it is an ordinary isolated write.
    func reconsider(from when: Date) {
        reconsiderFrom = min(reconsiderFrom ?? when, when)
    }

    /// An answer about a gap has been given or taken back.
    ///
    /// Not a `reconsider`, which throws the matched walking away and does
    /// every fix again: an answer is added on top of the walking rather
    /// than mixed into it — `walking` lays the confirmed stretches over a
    /// copy of the explored ground every run — so none of that work needs
    /// repeating to show one. What does have to go is the cached answer,
    /// because a quiet moment with no new fix returns it unchanged, and
    /// that is exactly the moment somebody closes the Fix gaps screen in.
    func answersChanged() {
        shown = nil
    }

    nonisolated static func guesses(for pending: [(id: String, gap: Gap, witness: GapWitness)])
        -> [(id: String, guess: RouteGuess, metres: Double, shape: [GeoCoordinate],
             runs: [StoredRun])] {
        // Leaving the app stops this. It is the one piece of work that maps
        // the whole street network from outside the engine, and it used to
        // run on regardless: the app would go to the background, the
        // teardown would give the forty-three megabytes back, and this
        // would read them straight in again — so an app that is meant to be
        // holding nothing sat on the city while iOS looked for something to
        // close. Checked before the map is read and again at every gap,
        // because a hundred gaps is a hundred searches.
        guard !pending.isEmpty, !Task.isCancelled,
              let network = CityNetwork.load() else { return [] }
        let guesser = RouteGuesser(network: network)
        var answers: [(id: String, guess: RouteGuess, metres: Double,
                       shape: [GeoCoordinate], runs: [StoredRun])] = []
        for item in pending {
            guard !Task.isCancelled else { return [] }
            answers.append(guess(item, with: guesser, in: network))
        }
        return answers
    }

    // MARK: Offering routes to be confirmed

    /// One gap's worth of offers, with the lines already taken off the
    /// network so the question can be drawn without opening it again.
    struct Offer: Sendable {
        var id: String
        var routes: [[Int32]]
        var shapes: [[GeoCoordinate]]
        var lengths: [Double]
        var runs: [[StoredRun]]
        var reason: String
        var mayDraw: Bool
        var pacedMetres: Double?
    }

    /// Up to three routes for each gap, for somebody to say yes or no to.
    ///
    /// Everything the question needs is taken while the network is open —
    /// the lines, the lengths, and the stretches that would be counted if
    /// the answer is yes — because the alternative is holding the city in
    /// memory for as long as somebody is looking at a question, and the
    /// whole of the last two rounds was about not doing that.
    nonisolated static func offers(for pending: [(id: String, gap: Gap, witness: GapWitness)],
                                   rides: [TravelJudge.Stretch]) -> [Offer] {
        guard !pending.isEmpty, !Task.isCancelled,
              let network = CityNetwork.load() else { return [] }
        let guesser = RouteGuesser(network: network)
        var offers: [Offer] = []
        for item in pending {
            guard !Task.isCancelled else { return [] }
            let suggestion = guesser.suggest(item.gap, witness: item.witness, rides: rides)
            var shapes: [[GeoCoordinate]] = []
            var runs: [[StoredRun]] = []
            for route in suggestion.routes {
                shapes.append(line(of: route, in: network,
                                   from: item.gap.before.coordinate))
                runs.append(guesser.runs(for: route, gap: item.gap, confident: true)
                    .map { StoredRun(edge: $0.edge, from: $0.from, to: $0.to,
                                     confidence: $0.confidence) })
            }
            offers.append(Offer(id: item.id, routes: suggestion.routes, shapes: shapes,
                                lengths: suggestion.lengths, runs: runs,
                                reason: suggestion.reason, mayDraw: suggestion.mayDraw,
                                pacedMetres: suggestion.pacedMetres))
        }
        return offers
    }

    /// A line somebody drew with a finger, snapped to real streets, with
    /// everything needed to keep it — or why there is no line.
    struct Drawing: Sendable {
        var route: [Int32] = []
        var shape: [GeoCoordinate] = []
        var metres: Double = 0
        var runs: [StoredRun] = []
        /// What to tell them, when there is nothing to show.
        var trouble: String?
        /// Taps that landed on no street, even where a line came out.
        var missed = 0
        var isLine: Bool { !route.isEmpty && shape.count > 1 }
    }

    nonisolated static func drawing(through taps: [GeoCoordinate]) -> Drawing {
        guard !taps.isEmpty else { return Drawing() }
        guard let network = CityNetwork.load() else {
            return Drawing(trouble: "the street map could not be opened")
        }
        let guesser = RouteGuesser(network: network)
        switch guesser.drawing(through: taps) {
        case .line(let drawn, let missed):
            let runs = guesser.runs(forDrawn: drawn.route)
                .map { StoredRun(edge: $0.edge, from: $0.from, to: $0.to,
                                 confidence: $0.confidence) }
            return Drawing(route: drawn.route, shape: drawn.shape, metres: drawn.metres,
                           runs: runs, missed: missed)
        case .missedTheStreets(let missed):
            return Drawing(trouble: missed == 1
                ? "That tap wasn't on a street. Tap the corners you walked past."
                : "Those taps weren't on streets. Tap the corners you walked past.",
                           missed: missed)
        case .doesNotJoinUp:
            return Drawing(trouble: "No walkable route joins those corners. "
                           + "Try tapping the corners in between.")
        case .needsMoreTaps:
            return Drawing(trouble: taps.count > 1
                ? "Those taps are all on the same corner. Tap another one."
                : nil)
        }
    }

    /// Lines laid out again, in walking order, for routes that were stored
    /// before `shape(of:)` existed.
    ///
    /// The answer itself is not touched: the streets somebody confirmed or
    /// drew are exactly the streets they confirmed or drew, and only the
    /// drawing of them was wrong. So this takes the stored route and hands
    /// back a line, and nothing else about the record changes.
    nonisolated static func relined(
        _ stored: [(id: String, route: [Int32], from: GeoCoordinate)]
    ) -> [(id: String, shape: [GeoCoordinate])] {
        guard !stored.isEmpty, let network = CityNetwork.load() else { return [] }
        return stored.compactMap { item in
            let shape = network.shape(of: item.route, startingNear: item.from)
            guard shape.count > 1 else { return nil }
            return (item.id, shape)
        }
    }

    /// The streets near a point, as lines, so a drawing screen can show
    /// what there is to tap on without holding the network open.
    nonisolated static func streetsAround(_ centre: GeoCoordinate, radius: Double)
        -> [[GeoCoordinate]] {
        guard let network = CityNetwork.load() else { return [] }
        return network.edges(near: centre, radius: radius).map { network.points(of: $0) }
    }

    /// A route as one line, in the direction it was walked.
    ///
    /// `from` is where the fixes stopped, which is the end the walk started
    /// at. Without it a route of a single street may be laid out either way
    /// round, and with the streets appended raw — as this did — every block
    /// stored in the opposite direction from the way it was walked came out
    /// reversed, so the line ran up a block, jumped back, and ran up the
    /// next.
    nonisolated static func line(of route: [Int32], in network: StreetNetwork,
                                 from start: GeoCoordinate? = nil) -> [GeoCoordinate] {
        network.shape(of: route, startingNear: start)
    }

    /// One gap, worked out while the network is open.
    private nonisolated static func guess(
        _ item: (id: String, gap: Gap, witness: GapWitness),
        with guesser: RouteGuesser, in network: StreetNetwork
    ) -> (id: String, guess: RouteGuess, metres: Double, shape: [GeoCoordinate],
          runs: [StoredRun]) {
        let guess = guesser.guess(item.gap, witness: item.witness)
        let metres = guess.routes.first.map { guesser.length(of: $0) } ?? 0
        // The line is taken now, while the network is open, so that
        // drawing it later needs nothing but the stored coordinates — and
        // in walking order, so it is a line rather than a zigzag.
        var shape: [GeoCoordinate] = []
        if let best = guess.routes.first {
            shape = line(of: best, in: network, from: item.gap.before.coordinate)
        }
        // The stretches are worked out now, while the network is
        // open and the gap's own ends are known, and stored. Drawing
        // them later then needs neither — and the ends are trimmed to
        // the gap rather than lighting whole blocks.
        var runs: [StoredRun] = []
        if let best = guess.routes.first, guess.verdict != .left {
            runs = guesser.runs(for: best, gap: item.gap,
                                confident: guess.verdict == .filled)
                .map { StoredRun(edge: $0.edge, from: $0.from, to: $0.to,
                                 confidence: $0.confidence) }
        }
        return (item.id, guess, metres, shape, runs)
    }

    /// A stretch of guessed route as it is kept on disk.
    struct StoredRun: Codable, Sendable {
        var edge: Int32
        var from: Double
        var to: Double
        var confidence: Double

        var run: MapMatcher.Run {
            MapMatcher.Run(edge: edge, from: from, to: to, confidence: confidence)
        }
    }

    /// What the map needs, or nil if nothing has changed since last time.
    ///
    /// `fixes` and `mark` are the caller's, and run wherever the caller
    /// lives — the main actor, because that is where SwiftData is. Only
    /// bytes and values cross back; the decoding and the matching happen
    /// here.
    func walking(for dataset: String, name: String,
                 mark: @Sendable () async -> SnappedStore.Fingerprint,
                 fixes: @Sendable (Date) async -> ([Data], [LocationSample]),
                 activity: @Sendable (Date, Date) async -> [GapWitness.Spell] = { _, _ in [] },
                 steps: @Sendable (Date, Date) async -> [TravelJudge.Steps] = { _, _ in [] },
                 guessed: @Sendable () async -> [MapMatcher.Run] = { [] },
                 now: Date = Date()) async -> SnappedWalking? {
        // Starting at all means the app is in front again.
        guard let network = CityNetwork.load() else { return nil }
        // Which generation of the engine this run belongs to. Reading the
        // record and the fixes happens on the main actor, and an actor
        // lets something else in at every await — so the app can go to
        // the background, and `release` can run, in the middle of this.
        // A run that comes back to find the world has been given away
        // must give its own work away too, rather than quietly reloading
        // the street map and the cache into an app that is meant to be
        // holding neither.
        // Keeping the street network is right when the dataset was
        // swapped under a map somebody is looking at: the next run needs
        // it back immediately. It is wrong when the dataset changed
        // because the app was left, and that is the same branch — so a
        // run that started before somebody left, and reached here after,
        // released everything *except* the forty-three megabytes of city
        // it had just mapped, and the app sat in the background holding
        // it. Measured: a hundred megabytes two minutes after leaving,
        // where letting go properly leaves thirty.
        if dataset != self.dataset {
            release(keepingNetwork: !Self.isStandingDown)
        }
        // Noted after that, not before: swapping datasets is a release
        // too, and a run that counted itself out because of its own
        // tidying up would never show anything at all.
        let generation = releases
        let size = CityNetwork.size
        if store == nil {
            store = SnappedStore(network: network,
                                 directory: URL.applicationSupportDirectory,
                                 name: name)
            self.dataset = dataset
        }
        guard let store else { return nil }

        let fingerprint = await mark()
        guard generation == releases, !Self.isStandingDown else { return nil }
        store.reconcile(with: fingerprint, networkSize: size)

        // Evidence that arrives late is about time already passed, and
        // matching only moves forwards: a walk skipped because nothing
        // could say whether it was a walk or a bus would stay skipped for
        // good. Where the phone's history has since answered for a time
        // already settled, that work is thrown away and done again. The
        // fixes are untouched — all of this is built back out of them.
        if let reconsider = reconsiderFrom,
           reconsider.timeIntervalSince1970 < store.upTo {
            store.forget()
            reconsiderFrom = nil
        }

        let since = store.start(networkSize: size)
        let (payloads, unsaved) = await fixes(since)
        guard generation == releases, !Self.isStandingDown else {
            // Let go of whatever was loaded on the way here.
            release()
            return nil
        }
        var samples: [LocationSample] = []
        for payload in payloads {
            samples.append(contentsOf: (try? PointCodec.decode(payload)) ?? [])
        }
        // The fixes the recorder is still holding, read without writing
        // them. Asking the recorder to write them instead meant a tiny
        // batch saved every four seconds for as long as the map was open,
        // which is a different record of the same walk depending on
        // whether anybody was watching it.
        samples.append(contentsOf: unsaved)

        // Riding is taken out here, before anything else sees the fixes.
        // This is the one place every figure on the map comes through —
        // the fog, the lit streets, the blocks, the percentages, the
        // mileage, the hexagon count and what is new today all derive
        // from what `store.add` is given — so filtering once here is what
        // makes them agree. A bus down an avenue would otherwise light
        // the avenue, and no amount of correcting the display afterwards
        // would unpick it from the counts.
        //
        // The fixes themselves are untouched on disk. This decides what
        // counts, not what is kept, and raising the rules version makes
        // every walk be judged again from the original record.
        //
        // The walks come back as groups, and they stay groups. Pouring them
        // into one array was how a bus ride stopped being a boundary: the
        // matcher saw two legs near each other and nothing to say that a
        // vehicle had been between them.
        var walks: [[LocationSample]] = [samples]
        if let earliest = samples.first?.timestamp, let latest = samples.last?.timestamp {
            let from = Date(timeIntervalSince1970: earliest)
            let to = Date(timeIntervalSince1970: latest)
            let spells = await activity(from, to)
            guard generation == releases, !Self.isStandingDown else {
                release()
                return nil
            }
            // Steps are the one piece of evidence that separates a real
            // two-minute walk between two buses from the false minute of
            // "walking" a phone reports in slow traffic. The judge has
            // always been able to use them; until now nothing but a test
            // ever handed it any.
            let counted = await steps(from, to)
            guard generation == releases, !Self.isStandingDown else {
                release()
                return nil
            }
            let onFoot = TravelJudge().walks(in: samples, spells: spells, steps: counted)
            let kept = onFoot.flatMap { $0 }
            leftOutAsRiding = samples.count - kept.count
            samples = kept
            walks = onFoot
        }

        let changed = store.add(walks: walks, since: since, networkSize: size,
                                fingerprint: fingerprint, now: now)
        // Standing still: no new fix, nothing settled, and an answer
        // already on screen. Doing it all again would cost a few hundred
        // milliseconds to arrive at the same picture.
        if !changed, let shown { return shown }
        // The percentages come from the same squares as the area figure:
        // one measurement, shared out between the places the squares fall
        // in, so the map and the numbers cannot disagree.
        // Guessed routes go in through the same door as walked ones, so
        // the map and the numbers cannot disagree about them: a filled gap
        // lights its streets and counts, an unsure one is drawn soft and
        // counts towards nothing. That rule already exists for stretches
        // the matcher was unsure of, and this reuses it rather than
        // inventing a second kind of soft.
        let guesses = await guessed()
        guard generation == releases, !Self.isStandingDown else {
            release()
            return nil
        }
        // Into a copy, never into the saved store. A guess is an opinion
        // that must stay rebuildable: written into Snapped.bin it would
        // outlive the rule that produced it, survive the switch being
        // turned off, and be indistinguishable from a street somebody
        // actually walked down.
        var shownGround = store.explored
        if !guesses.isEmpty {
            var leg = MapMatcher.Leg()
            leg.runs = guesses
            shownGround.add(leg)
        }

        let squares = shownGround.openedCells()
        var progress: MapProgress?
        if let geography = CityGeography.shared, let openable = CityOpenable.shared {
            progress = MapProgress.measure(opened: squares, geography: geography,
                                           openable: openable)
        }
        let result = SnappedWalking(clearing: Clearing(openings: shownGround.openings()),
                                    squareMetres: shownGround.squareMetres,
                                    metresWalked: shownGround.metresWalked,
                                    blocksFilled: shownGround.blocksFilled,
                                    progress: progress)
        guard generation == releases else {
            release()
            return nil
        }
        shown = result
        return result
    }

    /// Whether anything was built for this data, so a caller can tell a
    /// cold launch from a quiet moment.
    func hasResult(for dataset: String) -> Bool {
        self.dataset == dataset && shown != nil
    }

    /// Drops everything: the cache in memory, the shapes, and the street
    /// map itself. What is on disk stays, so coming back is a read rather
    /// than a rebuild.
    /// Counted up on every release, so a run that is already under way
    /// can tell that it is now working for nobody.
    private var releases = 0

    /// Release, but only if the departure that asked for it is still the
    /// current one and nobody has come back.
    ///
    /// The check has to happen here rather than before the call, because
    /// the wait is the whole problem: this may sit behind a match for ten
    /// seconds, and ten seconds is long enough to leave, return, and have
    /// the map drawn again. Tearing it down then would blank the map of
    /// somebody who is looking at it.
    @discardableResult
    func release(onExit exit: Int) -> Bool {
        guard Self.stillAway(onExit: exit) else {
            Self.log.notice("late release ignored; back on screen")
            return false
        }
        release()
        return true
    }

    func release(keepingNetwork: Bool = false) {
        releases &+= 1
        store = nil
        dataset = nil
        shown = nil
        if !keepingNetwork { CityNetwork.unload() }
        Self.log.notice("snapping released\(keepingNetwork ? ", network kept" : "")")
    }
}

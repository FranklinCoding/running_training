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
    nonisolated static func guesses(for pending: [(id: String, gap: Gap, witness: GapWitness)])
        -> [(id: String, guess: RouteGuess, metres: Double, shape: [GeoCoordinate])] {
        guard !pending.isEmpty, let network = CityNetwork.load() else { return [] }
        let guesser = RouteGuesser(network: network)
        return pending.map { item in
            let guess = guesser.guess(item.gap, witness: item.witness)
            let metres = guess.routes.first.map { guesser.length(of: $0) } ?? 0
            // The line is taken now, while the network is open, so that
            // drawing it later needs nothing but the stored coordinates.
            var shape: [GeoCoordinate] = []
            if let best = guess.routes.first {
                for edge in best {
                    for point in network.points(of: edge) where shape.last != point {
                        shape.append(point)
                    }
                }
            }
            return (item.id, guess, metres, shape)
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
                 now: Date = Date()) async -> SnappedWalking? {
        guard let network = CityNetwork.load() else { return nil }
        // Which generation of the engine this run belongs to. Reading the
        // record and the fixes happens on the main actor, and an actor
        // lets something else in at every await — so the app can go to
        // the background, and `release` can run, in the middle of this.
        // A run that comes back to find the world has been given away
        // must give its own work away too, rather than quietly reloading
        // the street map and the cache into an app that is meant to be
        // holding neither.
        if dataset != self.dataset { release(keepingNetwork: true) }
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
        guard generation == releases else { return nil }
        store.reconcile(with: fingerprint, networkSize: size)
        let since = store.start(networkSize: size)
        let (payloads, unsaved) = await fixes(since)
        guard generation == releases else {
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

        let changed = store.add(samples, since: since, networkSize: size,
                                fingerprint: fingerprint, now: now)
        // Standing still: no new fix, nothing settled, and an answer
        // already on screen. Doing it all again would cost a few hundred
        // milliseconds to arrive at the same picture.
        if !changed, let shown { return shown }
        // The percentages come from the same squares as the area figure:
        // one measurement, shared out between the places the squares fall
        // in, so the map and the numbers cannot disagree.
        let squares = store.explored.openedCells()
        var progress: MapProgress?
        if let geography = CityGeography.shared, let openable = CityOpenable.shared {
            progress = MapProgress.measure(opened: squares, geography: geography,
                                           openable: openable)
        }
        let result = SnappedWalking(clearing: Clearing(openings: store.explored.openings()),
                                    squareMetres: store.explored.squareMetres,
                                    metresWalked: store.explored.metresWalked,
                                    blocksFilled: store.explored.blocksFilled,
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

    func release(keepingNetwork: Bool = false) {
        releases &+= 1
        store = nil
        dataset = nil
        shown = nil
        if !keepingNetwork { CityNetwork.unload() }
        Self.log.notice("snapping released\(keepingNetwork ? ", network kept" : "")")
    }
}

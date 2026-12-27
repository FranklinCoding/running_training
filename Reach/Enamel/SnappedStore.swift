import Foundation
import ReachCore
import SwiftData
import os

/// Where the snapped walking is kept.
///
/// Deliberately not in SwiftData, and deliberately not next to the fixes.
///
/// Everything here is worked out from the recorded points, so none of it is
/// data in the sense that matters: lose the whole file and the only cost is
/// the minute it takes to work it out again. The fixes are the record. They
/// are never read except to read them, never written, never migrated and
/// never at risk from anything in this file — which is the point of keeping
/// the two apart. A schema change to the store that holds a year of
/// somebody's walking is a risk worth taking for a feature. It is not a risk
/// worth taking for a cache.
///
/// It also means the rules can change. A better matcher, a newer street map,
/// a different idea of how far round a block is far enough — any of those
/// bumps `rulesVersion`, the file is thrown away, and every walk ever
/// recorded is laid onto the new network from the original points.
final class SnappedStore: @unchecked Sendable {
    /// Bumped whenever the snapping would produce a different answer. The
    /// bundled network's own size is part of it, so rebuilding the map data
    /// rebuilds everybody's walks without anyone having to remember to.
    static let rulesVersion = 3

    private let log = Logger(subsystem: "com.reach.map", category: "snapped")
    private let url: URL
    private let network: StreetNetwork

    private(set) var explored: ExploredNetwork
    /// The timestamp of the last fix that has been snapped, so a new walk
    /// costs only itself.
    private(set) var upTo: Double = 0

    init?(network: StreetNetwork, directory: URL, name: String = "Snapped.bin") {
        self.network = network
        self.url = directory.appendingPathComponent(name)
        self.explored = ExploredNetwork(network: network)
    }

    // MARK: Keeping up

    /// Where to start reading fixes from, so the caller can fetch only what
    /// is new. A few minutes before the last snapped fix, because a walk in
    /// progress straddles that boundary: the piece already snapped and the
    /// piece just recorded should be matched as one walk rather than as two
    /// with a seam between them. Snapping a stretch twice is free, since the
    /// intervals merge.
    func start(networkSize: Int) -> Date {
        if upTo == 0 { load(networkSize: networkSize) }
        return Date(timeIntervalSince1970: upTo > 0 ? upTo - 300 : 0)
    }

    /// Snaps fixes that have been read out of the store already.
    ///
    /// Takes plain values rather than a `ModelContext`, so this can run away
    /// from the main thread without a SwiftData object ever crossing over.
    /// Nothing is written back: the fixes are the record, and the only thing
    /// anybody does to them is read them.
    func add(_ samples: [LocationSample], since: Date, networkSize: Int,
             fingerprint: Fingerprint? = nil) {
        if let fingerprint { self.fingerprint = fingerprint }
        let usable = samples.filter { $0.timestamp > since.timeIntervalSince1970 }
            .sorted { $0.timestamp < $1.timestamp }
        guard usable.count >= 2 else { return }
        let matcher = MapMatcher(network: network)
        explored.add(matcher.match(usable))
        upTo = max(upTo, usable[usable.count - 1].timestamp)
        save(networkSize: networkSize)
    }

    /// Throws the snapped geometry away so every walk is done again.
    ///
    /// Not destructive in any sense that matters: the fixes are untouched,
    /// and all of this is built back out of them.
    func forget() {
        explored = ExploredNetwork(network: network)
        upTo = 0
        fingerprint = Fingerprint(batches: 0, firstFix: 0)
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: On disk

    private struct Header: Codable {
        var rulesVersion: Int
        var networkSize: Int
        var upTo: Double
        /// A fingerprint of the recorded fixes this was built from: how many
        /// batches, and when the first one starts.
        ///
        /// Walking only ever adds to the record, so a cache can carry on
        /// from where it left off. Test mode does not play by that rule: it
        /// wipes the store and builds a different history, and the new
        /// history can easily end earlier than the old one did, so "snap
        /// everything after the last fix I snapped" would snap nothing and
        /// the map would show the walks of a preset that no longer exists.
        /// When the fingerprint does not match, everything is done again.
        var batches: Int = 0
        var firstFix: Double = 0
    }

    /// What the recorded fixes look like from outside: enough to tell that
    /// they are the same ones as last time.
    struct Fingerprint: Equatable, Sendable {
        var batches: Int
        var firstFix: Double
        init(batches: Int, firstFix: Double) {
            self.batches = batches
            self.firstFix = firstFix
        }
    }

    private(set) var fingerprint = Fingerprint(batches: 0, firstFix: 0)

    /// Checks the cache against the record and throws it away if they have
    /// parted company.
    func reconcile(with current: Fingerprint, networkSize: Int) {
        if upTo == 0 { load(networkSize: networkSize) }
        guard fingerprint.batches > 0 else { return }
        if current.batches < fingerprint.batches
            || abs(current.firstFix - fingerprint.firstFix) > 1 {
            log.notice("the recorded points changed underneath; snapping them all again")
            forget()
        }
    }

    /// What is stored, and nothing else: the covered intervals, the filled
    /// blocks and the open ground. Plain Codable, because this is a cache and
    /// a cache that cannot be read is a cache that gets rebuilt.
    private struct Saved: Codable {
        var header: Header
        var edges: [Int32]
        var intervals: [[Double]]
        var firstWalked: [Double]
        var blocks: [Int32]
        var ground: [[Double]]
    }

    private func load(networkSize: Int) {
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        guard saved.header.rulesVersion == Self.rulesVersion,
              saved.header.networkSize == networkSize else {
            // The rules or the street map changed. Everything gets done
            // again, from the fixes, which is why this is safe to throw away.
            log.notice("snapping rules changed; rebuilding from the recorded points")
            try? FileManager.default.removeItem(at: url)
            return
        }
        var rebuilt = ExploredNetwork(network: network)
        rebuilt.restore(edges: saved.edges, intervals: saved.intervals,
                        firstWalked: saved.firstWalked, blocks: saved.blocks,
                        ground: saved.ground)
        explored = rebuilt
        upTo = saved.header.upTo
        fingerprint = Fingerprint(batches: saved.header.batches,
                                  firstFix: saved.header.firstFix)
    }

    private func save(networkSize: Int) {
        var edges: [Int32] = []
        var intervals: [[Double]] = []
        var firstWalked: [Double] = []
        for (edge, stretch) in explored.stretches {
            edges.append(edge)
            intervals.append(stretch.intervals.flatMap { [$0.from, $0.to] })
            firstWalked.append(explored.firstWalked[edge] ?? 0)
        }
        let saved = Saved(
            header: Header(rulesVersion: Self.rulesVersion, networkSize: networkSize, upTo: upTo,
                           batches: fingerprint.batches, firstFix: fingerprint.firstFix),
            edges: edges, intervals: intervals, firstWalked: firstWalked,
            blocks: Array(explored.filledBlocks),
            ground: explored.openGround.map { $0.flatMap { [$0.latitude, $0.longitude] } })
        do {
            try JSONEncoder().encode(saved).write(to: url, options: .atomic)
        } catch {
            // A cache that will not save is a slower launch, not a lost walk.
            log.error("could not save the snapped walking: \(error.localizedDescription)")
        }
    }
}

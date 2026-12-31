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
    /// Raised to 6 when riding stopped counting. Every walk is matched
    /// again from the stored fixes, so a street that was only ever driven
    /// goes dark while a street also walked stays lit.
    /// 7: the subway. A phone that already ran the judge without it has
    /// stations drawn as circles of street, and those are in the saved
    /// file, so the file goes and every walk is matched again.
    static let rulesVersion = 10

    /// How long after its last fix a walk counts as over.
    ///
    /// Until then it is provisional: re-matched from its first fix every
    /// time and put down again in place of the last answer, never added to
    /// it. A walk being matched as it happens is matched on half the
    /// evidence — the matcher cannot know you were heading for the corner
    /// until you turn it — so its first guesses are its worst ones, and if
    /// they were kept the map would fill up with streets you never walked
    /// and blocks that filled in by mistake.
    ///
    /// Three minutes, which is four times the gap at which the matcher
    /// itself ends a leg, so nothing is ever settled that the matcher would
    /// still have been working on.
    static let settleAfter: TimeInterval = 180

    /// The most of a walk in progress that is re-matched each time.
    ///
    /// Re-matching the whole walk is the right answer and it costs more the
    /// longer the walk gets. Past this, the early part is settled so the
    /// work per update stays flat. A walk has to go on for three quarters
    /// of an hour without a pause before that happens.
    static let longestProvisional: TimeInterval = 45 * 60

    private let log = Logger(subsystem: "com.reach.map", category: "snapped")
    private let url: URL
    private let network: StreetNetwork

    /// Walks that are over. This is what is saved, and it only ever grows.
    private(set) var settled: ExploredNetwork
    /// Everything: the settled walks with the walk in progress laid on top.
    /// This is what the map draws and what the figures count.
    private(set) var explored: ExploredNetwork
    /// The timestamp of the last fix of the last walk that is over, so a
    /// new walk costs only itself.
    private(set) var upTo: Double = 0
    /// The newest fix that has been looked at. If nothing newer has
    /// arrived there is nothing to do, and standing still should cost
    /// nothing at all.
    private var newestSeen: Double = 0
    /// The legs of the walk in progress, held so they can be settled when
    /// it ends. A walk ends by nothing happening, so the moment it is over
    /// is a moment with no new fix in it: if settling only happened on the
    /// way through a re-match, a walk that finished would sit provisional
    /// for ever and never be written down.
    private var liveLegs: [MapMatcher.Leg] = []

    init?(network: StreetNetwork, directory: URL, name: String = "Snapped.bin") {
        self.network = network
        self.url = directory.appendingPathComponent(name)
        self.settled = ExploredNetwork(network: network)
        self.explored = ExploredNetwork(network: network)
    }

    // MARK: Keeping up

    /// Where to start reading fixes from, so the caller can fetch only what
    /// is new: the end of the last walk that is over.
    ///
    /// Everything after it is matched again on every update, which is the
    /// point — the walk in progress is one walk and gets matched as one,
    /// from its first fix, every time.
    func start(networkSize: Int) -> Date {
        if upTo == 0 { load(networkSize: networkSize) }
        return Date(timeIntervalSince1970: upTo)
    }

    /// Snaps fixes that have been read out of the store already.
    ///
    /// Takes plain values rather than a `ModelContext`, so this can run away
    /// from the main thread without a SwiftData object ever crossing over.
    /// Nothing is written back: the fixes are the record, and the only thing
    /// anybody does to them is read them.
    @discardableResult
    func add(_ samples: [LocationSample], since: Date, networkSize: Int,
             fingerprint: Fingerprint? = nil, now: Date = Date()) -> Bool {
        add(walks: [samples], since: since, networkSize: networkSize,
            fingerprint: fingerprint, now: now)
    }

    /// The same, for fixes that arrive already divided into separate walks.
    ///
    /// The division matters and cannot be recovered here: a ride between
    /// two walks leaves no trace in the fixes once the ride's own fixes
    /// have been taken out, so only the caller can say where one walk ended
    /// and the next began.
    @discardableResult
    func add(walks: [[LocationSample]], since: Date, networkSize: Int,
             fingerprint: Fingerprint? = nil, now: Date = Date()) -> Bool {
        // Whether the record underneath is a different one, worked out
        // before the new mark is taken down. Comparing an optional
        // argument with the stored one after assigning it is always a
        // difference, which quietly turned the whole "nothing new" check
        // off for every caller that did not pass a mark.
        let recordChanged = fingerprint != nil && fingerprint != self.fingerprint
        if let fingerprint { self.fingerprint = fingerprint }
        // Never earlier than what is already settled, whatever the caller
        // asks for. `start()` used to hand back a few minutes before the
        // last snapped fix so a walk straddling the boundary was matched as
        // one piece; now that a walk in progress is never settled in the
        // first place that overlap has no job left, and all it did was
        // settle the tail of a finished walk a second time — which is how
        // one crossing of a lawn became six.
        let floor = max(since.timeIntervalSince1970, upTo)
        let groups = walks.map { walk in
            walk.filter { $0.timestamp > floor }.sorted { $0.timestamp < $1.timestamp }
        }.filter { $0.count >= 2 }
        let usable = groups.flatMap { $0 }.sorted { $0.timestamp < $1.timestamp }
        guard usable.count >= 2 else { return false }
        // Nothing has happened since last time: the same walk would be
        // matched again, the same shapes built and the same squares
        // counted, for the same answer. Standing at a crossing for two
        // minutes should not be thirty seconds of work.
        let newest = usable[usable.count - 1].timestamp
        if newest == newestSeen, !recordChanged {
            // Nothing new, but the walk that was in progress may have ended
            // while nothing was happening — which is how walks end.
            return settle(networkSize: networkSize, now: now)
        }
        newestSeen = newest
        let matcher = MapMatcher(network: network)
        let legs = matcher.match(walks: groups)
        guard !legs.isEmpty else { return false }

        // A leg is over if nothing has been recorded on it for a while, or
        // if it has been going so long that re-matching all of it on every
        // update would start to cost something.
        let cutoff = now.timeIntervalSince1970 - Self.settleAfter
        let tooLong = now.timeIntervalSince1970 - Self.longestProvisional
        var finished: [MapMatcher.Leg] = []
        var live: [MapMatcher.Leg] = []
        for leg in legs {
            if leg.ended < cutoff || leg.started < tooLong {
                finished.append(leg)
            } else {
                live.append(leg)
            }
        }

        if !finished.isEmpty {
            settled.add(finished)
            upTo = max(upTo, finished.map(\.ended).max() ?? upTo)
            save(networkSize: networkSize)
        }
        liveLegs = live
        rebuild()
        return true
    }

    /// Writes down any part of the walk in progress that is now over.
    ///
    /// Returns whether anything moved, so a caller that is only here
    /// because the clock ticked can do nothing at all when nothing has.
    @discardableResult
    private func settle(networkSize: Int, now: Date) -> Bool {
        guard !liveLegs.isEmpty else { return false }
        let cutoff = now.timeIntervalSince1970 - Self.settleAfter
        let tooLong = now.timeIntervalSince1970 - Self.longestProvisional
        var finished: [MapMatcher.Leg] = []
        var still: [MapMatcher.Leg] = []
        for leg in liveLegs {
            if leg.ended < cutoff || leg.started < tooLong {
                finished.append(leg)
            } else {
                still.append(leg)
            }
        }
        guard !finished.isEmpty else { return false }
        settled.add(finished)
        upTo = max(upTo, finished.map(\.ended).max() ?? upTo)
        save(networkSize: networkSize)
        liveLegs = still
        rebuild()
        return true
    }

    /// The walk in progress replaces the last answer rather than adding to
    /// it: `settled` is the base every time, so a street the matcher
    /// guessed wrong goes dark again and a block it filled by mistake
    /// reopens.
    private func rebuild() {
        var combined = settled
        combined.add(liveLegs)
        explored = combined
    }

    /// Whether a walk is still being revised.
    var hasWalkInProgress: Bool { explored.metresWalked > settled.metresWalked }

    /// Throws the snapped geometry away so every walk is done again.
    ///
    /// Not destructive in any sense that matters: the fixes are untouched,
    /// and all of this is built back out of them.
    func forget() {
        settled = ExploredNetwork(network: network)
        explored = ExploredNetwork(network: network)
        upTo = 0
        newestSeen = 0
        liveLegs = []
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
        var kept: ExploredNetwork.Keepsake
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
        rebuilt.restore(saved.kept)
        settled = rebuilt
        explored = rebuilt
        upTo = saved.header.upTo
        fingerprint = Fingerprint(batches: saved.header.batches,
                                  firstFix: saved.header.firstFix)
    }

    private func save(networkSize: Int) {
        let saved = Saved(
            header: Header(rulesVersion: Self.rulesVersion, networkSize: networkSize, upTo: upTo,
                           batches: fingerprint.batches, firstFix: fingerprint.firstFix),
            kept: settled.keepsake)
        do {
            try JSONEncoder().encode(saved).write(to: url, options: .atomic)
        } catch {
            // A cache that will not save is a slower launch, not a lost walk.
            log.error("could not save the snapped walking: \(error.localizedDescription)")
        }
    }
}

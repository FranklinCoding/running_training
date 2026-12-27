import Foundation
import ReachCore
import os

/// The bundled street network, read once and kept.
///
/// Memory-mapped, so the 43 MB is pages the system can drop and fetch again
/// rather than 43 MB the app is holding on to. Nothing is downloaded, now or
/// ever: the file is in the app.
///
/// Loaded behind a plain lock rather than as a lazy `static let`. A lazy
/// global is initialised under `swift_once`, and reading this one takes
/// seconds — long enough that doing it there is asking for trouble, and it
/// found some. A lock that is held for the duration and released is the
/// boring version, and the boring version is the one that works.
enum CityNetwork {
    private static let log = Logger(subsystem: "com.reach.map", category: "network")
    private static let lock = NSLock()
    nonisolated(unsafe) private static var loaded: StreetNetwork?
    nonisolated(unsafe) private static var tried = false
    nonisolated(unsafe) private static var bytes = 0

    /// How big the file is, which doubles as the version of the map data:
    /// a new network means every walk is laid onto it again.
    static var size: Int { lock.withLock { bytes } }

    /// Lets go of the street map.
    ///
    /// Forty-three megabytes and the index over it, which is most of what
    /// this app holds. While the app is in the background it is only awake
    /// to write down a fix, and an app holding a street map it is not
    /// drawing is an app iOS closes first — which, for a walking app, means
    /// losing the rest of the walk.
    ///
    /// The size is kept, because the saved snapping is keyed to it and that
    /// is true whether the map is in memory or not.
    static func unload() {
        lock.withLock {
            guard loaded != nil else { return }
            loaded = nil
            tried = false
            log.notice("street network released")
        }
    }

    static func load() -> StreetNetwork? {
        lock.lock()
        defer { lock.unlock() }
        if tried { return loaded }
        tried = true
        guard let url = Bundle.main.url(forResource: "Network", withExtension: "bin") else {
            log.error("Network.bin is not in the bundle")
            return nil
        }
        do {
            let started = Date()
            // Mapped, not read. The file is the memory: a page of the city
            // arrives when something asks about that part of the city, and
            // the system may take any page back whenever it needs the room,
            // because it can always get it again from the bundle.
            guard var network = try StreetNetwork(contentsOf: url) else {
                log.error("could not map the street network")
                return nil
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
                ?? 0
            bytes = size ?? 0

            // The index over it: thirty megabytes of counting that would
            // otherwise happen at every launch and stay in memory for the
            // session. Worked out once on the phone and mapped ever after.
            let cache = URL.applicationSupportDirectory
                .appendingPathComponent("NetworkIndex-\(StreetNetwork.indexVersion)-\(bytes).bin")
            if !network.useIndex(at: cache) {
                let counting = Date()
                network.buildIndexIfNeeded()
                try? FileManager.default.createDirectory(
                    at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
                try? network.indexBytes().write(to: cache, options: .atomic)
                Self.sweepOldIndexes(keeping: cache)
                log.notice("""
                    street index worked out in \
                    \(Date().timeIntervalSince(counting), format: .fixed(precision: 2)) s \
                    and written down
                    """)
                _ = network.useIndex(at: cache)
            }
            loaded = network
            log.notice("""
                street network: \(network.edges.count) edges, \(network.blocks.count) blocks, \
                \(bytes / 1_048_576) MB mapped, ready in \
                \(Date().timeIntervalSince(started), format: .fixed(precision: 2)) s
                """)
        } catch {
            // Without it the map still draws and the walking is still
            // recorded; there is simply no fog and no snapping.
            log.error("could not read the street network: \(error.localizedDescription)")
        }
        return loaded
    }

    /// Throws away index files for a street map that is no longer the one
    /// in the bundle. They are rebuilt on demand, so losing one costs a
    /// few seconds, once.
    private static func sweepOldIndexes(keeping: URL) {
        let directory = URL.applicationSupportDirectory
        let files = (try? FileManager.default.contentsOfDirectory(at: directory,
                                                                  includingPropertiesForKeys: nil))
            ?? []
        for file in files where file.lastPathComponent.hasPrefix("NetworkIndex-")
            && file != keeping {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// What has been read, without reading it.
    static var current: StreetNetwork? { lock.withLock { loaded } }

    /// Whether anything has tried to read it yet. Used by a test that
    /// checks nothing touches it while the app is in the background: iOS
    /// wakes this app to record a fix, and reading forty-three megabytes
    /// to draw a map nobody is looking at is how a walking app becomes the
    /// reason somebody's phone is flat.
    static var hasBeenAskedFor: Bool { lock.withLock { tried } }
}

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

    /// Reads it if it has not been read. Safe from any thread; the first
    /// caller does the work and the rest wait for it.
    @discardableResult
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
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let started = Date()
            let network = try StreetNetwork(data: data)
            loaded = network
            bytes = data.count
            log.notice("""
                street network: \(network.edges.count) edges, \(network.blocks.count) blocks, \
                \(data.count / 1_048_576) MB, read in \
                \(Date().timeIntervalSince(started), format: .fixed(precision: 2)) s
                """)
        } catch {
            // Without it the map still draws and the walking is still
            // recorded; there is simply no fog and no snapping.
            log.error("could not read the street network: \(error.localizedDescription)")
        }
        return loaded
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

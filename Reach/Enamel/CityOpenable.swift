import Foundation
import ReachCore
import os

/// How much there is to open in each place, read from the bundle.
///
/// Two and a half kilobytes, worked out when the map data was built. It is
/// the bottom of every percentage the app shows, and it is a property of
/// the street map and the city's boundaries, so it never changes on a
/// phone and there is nothing to work out here.
enum CityOpenable {
    private static let log = Logger(subsystem: "com.reach.app", category: "openable")
    nonisolated(unsafe) private static var loaded: OpenableGround?
    nonisolated(unsafe) private static var tried = false
    private static let lock = NSLock()

    static var shared: OpenableGround? {
        lock.lock()
        defer { lock.unlock() }
        if tried { return loaded }
        tried = true
        guard let url = Bundle.main.url(forResource: "Openable", withExtension: "bin") else {
            log.error("Openable.bin is not in the bundle")
            return nil
        }
        do {
            loaded = try OpenableGround(data: Data(contentsOf: url))
            log.notice("openable ground: \(loaded?.all.count ?? 0) places")
        } catch {
            log.error("could not read the openable ground: \(error.localizedDescription)")
        }
        return loaded
    }

    static func unload() {
        lock.lock()
        defer { lock.unlock() }
        guard loaded != nil else { return }
        loaded = nil
        tried = false
        log.notice("openable ground released")
    }
}

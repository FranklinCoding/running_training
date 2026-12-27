import Foundation
import ReachCore
import OSLog

/// The city, loaded once from the file bundled with the app.
///
/// `Geography.bin` is built on a Mac by `tools/build-geography` from NYC Open
/// Data's 2020 Neighborhood Tabulation Areas and shipped inside the app. The
/// phone downloads nothing, ever: the brief's first rule is that location
/// history never leaves this device, and a geography service would be a
/// request saying where somebody is asking about.
enum CityGeography {
    private static let logger = Logger(subsystem: "com.reach.app", category: "geography")

    /// Nil only if the bundled file is missing or damaged, which would be a
    /// broken build rather than anything a person can cause. Everything that
    /// reads this copes with nil by showing no percentages at all, which is
    /// the same thing Stage 2 did and is still better than a wrong number.
    /// Held rather than kept: the boundaries are only wanted while there
    /// is a screen to show them on, and an app in the background that is
    /// holding the shape of every neighbourhood is an app iOS has a reason
    /// to close. `unload()` gives them back; the next reader loads them
    /// again in a few milliseconds.
    nonisolated(unsafe) private static var loaded: Geography?
    nonisolated(unsafe) private static var tried = false
    private static let lock = NSLock()

    static var shared: Geography? {
        lock.lock()
        defer { lock.unlock() }
        if tried { return loaded }
        tried = true
        guard let url = Bundle.main.url(forResource: "Geography", withExtension: "bin") else {
            logger.error("Geography.bin is not in the bundle")
            return nil
        }
        do {
            let geography = try Geography(data: try Data(contentsOf: url, options: .mappedIfSafe))
            logger.info("geography: \(geography.areas.count) areas, \(geography.cityHexagonTotal) hexagons")
            loaded = geography
        } catch {
            logger.error("geography unreadable: \(String(describing: error), privacy: .public)")
        }
        return loaded
    }

    static func unload() {
        lock.lock()
        defer { lock.unlock() }
        guard loaded != nil else { return }
        loaded = nil
        tried = false
        logger.notice("geography released")
    }
}

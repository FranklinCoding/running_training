// Debug builds only, like everything in Design/.
#if DEBUG
import Foundation
import SwiftData
import OSLog

/// Opens your own recorded history so the explored layers can be looked at
/// on real walks instead of generated ones.
///
/// It is opened **read-only**, and not as a promise: `allowsSave: false` is
/// SwiftData's own switch, so a write is refused by the framework rather
/// than avoided by this code remembering not to. Nothing here inserts,
/// deletes or saves, and nothing here can.
///
/// It also never leaves the phone. The design preview is a debug-only
/// screen; the screenshots in the repo are all generated test data, and
/// a picture of real walking is not something to commit to a public repo.
@MainActor
enum RealHistory {
    private static let logger = Logger(subsystem: "com.reach.app", category: "design")

    /// Where the app's own database lives: the default SwiftData store,
    /// beside the test one.
    static var storeURL: URL {
        URL.applicationSupportDirectory.appending(path: "default.store")
    }

    static var exists: Bool {
        FileManager.default.fileExists(atPath: storeURL.path)
    }

    private static var opened: ModelContainer?

    /// A container on the real store that cannot write to it. Returns nil
    /// if there is no store yet, or if it will not open — in which case
    /// the preview stays on test data rather than showing nothing.
    static func container() -> ModelContainer? {
        if let opened { return opened }
        guard exists else { return nil }
        let schema = Schema([PointBatch.self, ExploredCell.self, RecorderLogEntry.self,
                             GapRecord.self, MotionSpellRecord.self,
                             MotionHistoryMark.self])
        do {
            let made = try ModelContainer(
                for: schema,
                configurations: ModelConfiguration(schema: schema, url: storeURL,
                                                   allowsSave: false))
            opened = made
            return made
        } catch {
            logger.error("Real history unavailable: \(error.localizedDescription)")
            return nil
        }
    }

    static func context() -> ModelContext? {
        container().map { ModelContext($0) }
    }

    /// Lets go of the real store when the preview that asked for it closes,
    /// so nothing of yours is left open behind a screen that is no longer
    /// on.
    static func close() {
        opened = nil
    }
}
#endif

import Foundation
import SwiftData

/// The app's long-lived objects. Created once, at launch, whether or not any
/// UI is shown (background relaunches have none).
@MainActor
final class AppServices {
    static let shared = AppServices()

    let container: ModelContainer
    /// What is known about the stretches nothing was recorded for.
    let gaps: GapKeeper
    /// What Core Motion said somebody was doing, kept past iOS's week.
    let activity: ActivityHistory
    let store: RecordingStore
    let coverage: CoverageModel
    let permissions: Permissions
    let recorder: LocationRecorder
    #if DEBUG
    /// Test mode's own database, created alongside the real one and never
    /// mixed with it.
    let testMode: TestModeController
    #endif

    private init() {
        do {
            // Stored in Application Support with iOS's default file protection
            // (readable after first unlock, so background recording can write to it).
            // Included in the user's iCloud/Finder device backups like other app data.
            container = try ModelContainer(for: PointBatch.self, ExploredCell.self,
                                           RecorderLogEntry.self, GapRecord.self,
                                           MotionSpellRecord.self, MotionHistoryMark.self)
        } catch {
            fatalError("Could not open the Reach database: \(error)")
        }
        store = RecordingStore(context: container.mainContext)
        gaps = GapKeeper(store: store)
        activity = ActivityHistory(store: store)
        // Not read here. See `CoverageModel.ready()`: a background
        // relaunch has no map to draw and must not pay for one.
        let cellStore = store
        coverage = CoverageModel(read: { cellStore.allCells() })
        permissions = Permissions()
        recorder = LocationRecorder(store: store, coverage: coverage)
        recorder.history = activity
        // An unfinished activity only continues for as long as the app was
        // running to see it continue.
        activity.lastAlive = { [weak recorder] in recorder?.life.lastAlive }
        gaps.history = activity
        #if DEBUG
        testMode = TestModeController()
        #endif
    }
}

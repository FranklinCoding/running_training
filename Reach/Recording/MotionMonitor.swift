import CoreMotion
import ReachCore

/// Live Core Motion activity while the app is awake. (Phase 2 also reads
/// the 7-day activity history to label trips after the fact.)
@MainActor
final class MotionMonitor {
    private let manager = CMMotionActivityManager()
    private var running = false

    static var isAvailable: Bool { CMMotionActivityManager.isActivityAvailable() }

    /// Whether Core Motion can actually be asked: the hardware is there
    /// and permission has not been refused. "Not determined" counts as
    /// usable — asking is what prompts for it.
    static var isUsable: Bool {
        guard isAvailable else { return false }
        switch CMMotionActivityManager.authorizationStatus() {
        case .denied, .restricted: return false
        default: return true
        }
    }

    func start(_ handler: @escaping @MainActor (MotionKind, _ confident: Bool, Date) -> Void) {
        guard Self.isAvailable, !running else { return }
        switch CMMotionActivityManager.authorizationStatus() {
        case .denied, .restricted:
            return
        default:
            break
        }
        running = true
        manager.startActivityUpdates(to: .main) { activity in
            guard let activity else { return }
            let kind = MotionKind.classify(stationary: activity.stationary, walking: activity.walking,
                                           running: activity.running, cycling: activity.cycling,
                                           automotive: activity.automotive)
            let confident = activity.confidence != .low
            let date = activity.startDate
            MainActor.assumeIsolated { handler(kind, confident, date) }
        }
    }

    /// What Core Motion's stored history says about the last stretch.
    ///
    /// Live updates only tell you about changes, so after one "walking"
    /// event a walk is silent. Before switching GPS off on the strength of
    /// that silence, the history is asked whether any of it was movement.
    func recentlyMoved(since: Date, _ handler: @escaping @MainActor (Bool) -> Void) {
        guard Self.isAvailable else {
            handler(false)
            return
        }
        manager.queryActivityStarting(from: since, to: Date(), to: .main) { activities, _ in
            let moved = (activities ?? []).contains { activity in
                guard activity.confidence != .low else { return false }
                return MotionKind.classify(stationary: activity.stationary, walking: activity.walking,
                                           running: activity.running, cycling: activity.cycling,
                                           automotive: activity.automotive).isMoving
            }
            MainActor.assumeIsolated { handler(moved) }
        }
    }

    func stop() {
        guard running else { return }
        manager.stopActivityUpdates()
        running = false
    }
}

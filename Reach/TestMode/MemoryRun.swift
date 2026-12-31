#if DEBUG
import Foundation
import SwiftUI
import UIKit

/// Walks the app through the points memory is worth measuring at, and
/// prints what it finds.
///
/// Driven by a launch argument so the sequence is the same every time and
/// nobody has to hold a stopwatch. Debug builds only, like everything
/// else in test mode. It measures `phys_footprint`, which is the figure
/// iOS's limits are written against, and the longest the main thread was
/// blocked for between one mark and the next.
@MainActor
enum MemoryRun {
    static var isOn: Bool { UserDefaults.standard.bool(forKey: "memoryRun") }

    /// How long "ten minutes of map use" lasts. Overridable so the run can
    /// be rehearsed in one minute before it is left to take twelve.
    static var mapMinutes: Double {
        let asked = UserDefaults.standard.double(forKey: "mapMinutes")
        return asked > 0 ? asked : 10
    }

    static func mark(_ what: String) {
        let stalls = MemoryWatch.Stalls.shared.worstSoFar()
        print(String(format: "MEM %-34@ %7.1f MB   worst main-thread block %.0f ms"
                     + (stalls.over250 > 0 ? "  (\(stalls.over250) over 250 ms)" : ""),
                     what as NSString, MemoryWatch.megabytes, stalls.seconds * 1000))
    }

    /// The map has been on screen for ten minutes, then Fix Gaps is
    /// opened. Returns when it is time for the app to be sent away.
    static func run(openFixGaps: @escaping () -> Void) async {
        mark("map shown")
        try? await Task.sleep(for: .seconds(mapMinutes * 60))
        mark("after \(Int(mapMinutes)) min of map")
        openFixGaps()
        try? await Task.sleep(for: .seconds(20))
        mark("Fix Gaps open")
        print("MEM ready to be left")
        await watchLeaving()
    }

    /// Prints the footprint at five, thirty and a hundred and twenty
    /// seconds after the app is put away.
    ///
    /// Driven by UIKit's own notification rather than by SwiftUI's scene
    /// phase, because this has to be measured from the moment iOS says
    /// the app went away, not from the moment a view happens to notice.
    static func watchLeaving() async {
        for await _ in NotificationCenter.default.notifications(
            named: UIApplication.didEnterBackgroundNotification) {
            let left = Date()
            for at in [5.0, 30.0, 120.0] {
                let wait = at - Date().timeIntervalSince(left)
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                mark("\(Int(at)) s after leaving")
            }
            return
        }
    }
}
#endif

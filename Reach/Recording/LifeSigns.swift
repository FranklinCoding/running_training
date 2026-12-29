import Foundation
import UIKit
#if canImport(MetricKit) && !targetEnvironment(simulator)
import MetricKit
#endif

/// What the app knows about its own last moments.
///
/// An app that stops recording without warning leaves a log that cannot
/// distinguish being killed, crashing, and quietly never being scheduled
/// again: all three look like a gap with nothing written in it. A mark is
/// kept now, outside the database, so that whatever happens the following
/// launch can say when the app was last running and what it was doing.
///
/// Nothing here guesses. If iOS does not say why the app went away, the
/// log says that it does not know.
@MainActor
final class LifeSigns {
    private enum Key {
        static let at = "reach.lastAlive.at"
        static let state = "reach.lastAlive.state"
        static let mode = "reach.lastAlive.mode"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// What the last launch left behind, if anything.
    struct LastSeen {
        var at: Date
        /// Foreground, background or inactive, as iOS reported it.
        var state: String
        /// What the recorder was doing: moving, resting, waiting, off.
        var mode: String
    }

    var lastSeen: LastSeen? {
        let seconds = defaults.double(forKey: Key.at)
        guard seconds > 0 else { return nil }
        return LastSeen(at: Date(timeIntervalSince1970: seconds),
                        state: defaults.string(forKey: Key.state) ?? "unknown",
                        mode: defaults.string(forKey: Key.mode) ?? "unknown")
    }

    /// Writes down that the app is alive, and what it is doing. Cheap
    /// enough to call from the recorder's own clock.
    /// When the app was last known to be running, as far as anything was
    /// written down. Nil before the first mark is ever made.
    var lastAlive: Date? {
        let at = defaults.double(forKey: Key.at)
        return at > 0 ? Date(timeIntervalSince1970: at) : nil
    }

    func mark(mode: String, now: Date = Date()) {
        defaults.set(now.timeIntervalSince1970, forKey: Key.at)
        defaults.set(Self.describe(UIApplication.shared.applicationState), forKey: Key.state)
        defaults.set(mode, forKey: Key.mode)
    }

    static func describe(_ state: UIApplication.State) -> String {
        switch state {
        case .active: return "in the foreground"
        case .inactive: return "inactive"
        case .background: return "in the background"
        @unknown default: return "unknown"
        }
    }

    /// One line for the log, in plain words, about the gap since the app
    /// was last heard from.
    func reportOnLaunch(openedByLocationEvent: Bool, now: Date = Date()) -> String {
        let state = Self.describe(UIApplication.shared.applicationState)
        let how = openedByLocationEvent
            ? "Relaunched in the background for a location event"
            : "Started \(state)"
        guard let seen = lastSeen else {
            return "\(how). No record of being alive before this."
        }
        let away = now.timeIntervalSince(seen.at)
        return String(format: "%@. Last alive %@ ago, %@, %@.",
                      how, Self.plainly(away), seen.state, seen.mode)
    }

    nonisolated static func plainly(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        if s < 90 { return String(format: "%.0f s", s) }
        if s < 5400 { return String(format: "%.0f min", s / 60) }
        return String(format: "%.1f h", s / 3600)
    }
}

/// Why the app went away last time, from iOS rather than from guesswork.
///
/// MetricKit hands over the previous day's exit counts and any crash
/// reports. It does nothing in the simulator, so this is device-only and
/// says so rather than inventing a reason.
@MainActor
final class ExitReasons: NSObject {
    private let report: @MainActor (String) -> Void

    init(report: @escaping @MainActor (String) -> Void) {
        self.report = report
        super.init()
    }

    func startListening() {
        #if canImport(MetricKit) && !targetEnvironment(simulator)
        MXMetricManager.shared.add(self)
        #else
        report("MetricKit is not available here, so there is nothing to say "
               + "about how the app last ended")
        #endif
    }
}

#if canImport(MetricKit) && !targetEnvironment(simulator)
extension ExitReasons: MXMetricManagerSubscriber {
    nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
        let lines = payloads.compactMap { payload -> String? in
            guard let exits = payload.applicationExitMetrics else { return nil }
            let background = exits.backgroundExitData
            var reasons: [String] = []
            func note(_ count: Int, _ what: String) {
                if count > 0 { reasons.append("\(count) × \(what)") }
            }
            note(background.cumulativeMemoryResourceLimitExitCount, "over the memory limit")
            note(background.cumulativeCPUResourceLimitExitCount, "over the CPU limit")
            note(background.cumulativeBadAccessExitCount, "bad access")
            note(background.cumulativeAbnormalExitCount, "abnormal exit")
            note(background.cumulativeAppWatchdogExitCount, "watchdog")
            note(background.cumulativeSuspendedWithLockedFileExitCount,
                 "suspended holding a locked file")
            note(background.cumulativeIllegalInstructionExitCount, "illegal instruction")
            note(background.cumulativeNormalAppExitCount, "ended normally")
            guard !reasons.isEmpty else { return nil }
            return "How the app ended in the background: " + reasons.joined(separator: ", ")
        }
        Task { @MainActor in for line in lines { self.report(line) } }
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let lines = payloads.flatMap { payload -> [String] in
            var found: [String] = []
            for crash in payload.crashDiagnostics ?? [] {
                let reason = crash.terminationReason ?? "no reason given"
                found.append("Crash reported by iOS: \(reason)")
            }
            for hang in payload.hangDiagnostics ?? [] {
                found.append(String(format: "Hang reported by iOS: %.1f s",
                                    hang.hangDuration.value))
            }
            return found
        }
        Task { @MainActor in for line in lines { self.report(line) } }
    }
}
#endif

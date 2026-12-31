import Foundation

/// What the app is actually costing, and how long it has blocked the
/// screen for.
///
/// Two numbers that decide whether iOS keeps the app alive, and neither
/// of them was measurable from inside it. The first is `phys_footprint`,
/// which is the figure iOS's own memory limits and jetsam are written
/// against — not the resident size Xcode's gauge shows, and not what
/// `mach_task_basic_info.resident_size` reports, both of which can be
/// out by a long way once a file is mapped. The second is how long the
/// main thread has gone without being able to run anything, because a
/// hitch nobody timed is a hitch nobody fixes.
enum MemoryWatch {
    /// The app's dirty footprint in bytes: what iOS counts against it.
    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size
                                           / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return UInt64(info.phys_footprint)
    }

    static var megabytes: Double { Double(footprint()) / 1_048_576 }

    static var said: String { String(format: "%.0f MB", megabytes) }

    // MARK: How long the screen has been blocked for

    /// The longest the main thread has been unable to run, since the last
    /// time this was read.
    ///
    /// Measured by a timer that asks the main thread to tick, from a
    /// thread of its own: if the tick is late, the main thread was busy
    /// for the difference. It cannot see a block shorter than the tick,
    /// and it does not try to say what the block was — only that there
    /// was one, how long, and roughly when.
    @MainActor
    final class Stalls {
        static let shared = Stalls()

        private(set) var longest: Double = 0
        private(set) var longestAt: Date?
        private(set) var over250: Int = 0
        private var ticker: Timer?
        private var lastTick = Date()
        /// How often the main thread is asked to tick.
        private let every: TimeInterval = 0.05

        func start() {
            guard ticker == nil else { return }
            lastTick = Date()
            let timer = Timer(timeInterval: every, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            // Common modes, or scrolling the map would look like a stall
            // every time: the default run-loop mode stops firing while a
            // tracking loop is up, and that is not the main thread being
            // blocked, it is the timer being ignored.
            RunLoop.main.add(timer, forMode: .common)
            ticker = timer
        }

        func stop() {
            ticker?.invalidate()
            ticker = nil
        }

        private func tick() {
            let now = Date()
            let late = now.timeIntervalSince(lastTick) - every
            lastTick = now
            guard late > 0 else { return }
            if late > 0.25 { over250 += 1 }
            if late > longest {
                longest = late
                longestAt = now
            }
        }

        /// The worst block since this was last asked, and a reset.
        func worstSoFar() -> (seconds: Double, at: Date?, over250: Int) {
            let was = (longest, longestAt, over250)
            longest = 0
            longestAt = nil
            over250 = 0
            return was
        }
    }
}

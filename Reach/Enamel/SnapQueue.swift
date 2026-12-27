import Foundation

/// Decides when the snapper runs and whose answers are worth keeping.
///
/// Small enough to look at and to test, which is the reason it is a type of
/// its own rather than three pieces of state in a view. The rules:
///
/// - One run at a time. Matching a long walk is seconds of work and two of
///   them at once is twice the work for one answer.
/// - A request that arrives while one is running is remembered, not
///   dropped. The first version simply returned, so a walk could finish
///   with the map still showing where it was a minute earlier.
/// - An answer is only shown if it is about the data that is on screen now.
///   Test mode can be switched, or a preset rebuilt, while a run is in
///   flight, and the answer that comes back is then about a store nobody is
///   looking at.
struct SnapQueue {
    private(set) var running = false
    private(set) var wantsAnother = false
    private(set) var runningFor = ""

    /// Starts a run if nothing is going. Otherwise remembers that one is
    /// wanted and says no.
    mutating func begin(dataset: String) -> Bool {
        guard !running else {
            wantsAnother = true
            return false
        }
        running = true
        runningFor = dataset
        return true
    }

    /// Whether the answer that has just come back is about what is on
    /// screen. If it is not, another run is owed.
    mutating func accepts(dataset: String, now: String) -> Bool {
        guard dataset == now else {
            wantsAnother = true
            return false
        }
        return true
    }

    /// The run is over and whatever was owed has been started.
    mutating func finish() {
        running = false
        wantsAnother = false
    }
}

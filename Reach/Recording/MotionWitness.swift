import CoreMotion
import Foundation
import ReachCore

/// Copies what Core Motion remembers about a gap into our own storage,
/// before iOS throws it away.
///
/// iOS keeps the pedometer and the activity history for about seven days.
/// After that the only record of a walk GPS missed is gone for good — so
/// this runs at launch, takes a small summary of every gap it can still
/// see, and stores it whether or not anything is ever guessed from it.
/// Evidence first, opinions later.
@MainActor
final class MotionWitness {
    private let pedometer = CMPedometer()
    private let activity = CMMotionActivityManager()

    /// Roughly how far back iOS will answer for. Kept a little short of
    /// the seven days it advertises, because the edge is not sharp.
    static let remembers: TimeInterval = 6.5 * 24 * 3600

    static var canCount: Bool { CMPedometer.isStepCountingAvailable() }
    static var canTell: Bool { CMMotionActivityManager.isActivityAvailable() }

    /// Whether this gap is still young enough for iOS to answer about.
    static func stillRemembered(_ gap: Gap, now: Date = .now) -> Bool {
        now.timeIntervalSince1970 - gap.start <= remembers
    }

    func witness(for gap: Gap) async -> GapWitness {
        let from = Date(timeIntervalSince1970: gap.start)
        let to = Date(timeIntervalSince1970: gap.end)
        async let steps = countSteps(from: from, to: to)
        async let spells = activities(from: from, to: to)
        let (counted, told) = await (steps, spells)

        return GapWitness(start: gap.start, end: gap.end,
                          steps: counted?.steps, metres: counted?.metres,
                          floorsUp: counted?.up, floorsDown: counted?.down,
                          spells: told,
                          asked: true)
    }

    private func countSteps(from: Date, to: Date)
        async -> (steps: Int, metres: Double?, up: Int?, down: Int?)? {
        guard Self.canCount else { return nil }
        return await withCheckedContinuation { continuation in
            pedometer.queryPedometerData(from: from, to: to) { data, _ in
                guard let data else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: (
                    steps: data.numberOfSteps.intValue,
                    metres: data.distance?.doubleValue,
                    up: data.floorsAscended?.intValue,
                    down: data.floorsDescended?.intValue))
            }
        }
    }

    /// Core Motion's activity history, turned into runs of one kind each.
    /// It reports a change at a time, so each entry lasts until the next.
    private func activities(from: Date, to: Date) async -> [GapWitness.Spell] {
        guard Self.canTell else { return [] }
        return await withCheckedContinuation { continuation in
            activity.queryActivityStarting(from: from, to: to, to: .main) { found, _ in
                guard let found, !found.isEmpty else {
                    continuation.resume(returning: [])
                    return
                }
                var spells: [GapWitness.Spell] = []
                for (index, entry) in found.enumerated() {
                    guard entry.confidence != .low else { continue }
                    let start = entry.startDate.timeIntervalSince1970
                    let next = index + 1 < found.count
                        ? found[index + 1].startDate.timeIntervalSince1970
                        : to.timeIntervalSince1970
                    let seconds = max(0, next - start)
                    guard seconds > 0 else { continue }
                    let kind = MotionKind.classify(stationary: entry.stationary,
                                                   walking: entry.walking,
                                                   running: entry.running,
                                                   cycling: entry.cycling,
                                                   automotive: entry.automotive)
                    // Join runs of the same kind rather than listing every
                    // report of it.
                    if var last = spells.last, last.kind == kind {
                        last.seconds += seconds
                        spells[spells.count - 1] = last
                    } else {
                        spells.append(.init(kind: kind, start: start, seconds: seconds))
                    }
                }
                continuation.resume(returning: spells)
            }
        }
    }
}

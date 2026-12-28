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

    /// "Nothing happened" and "nobody answered" look identical in the
    /// stored witness unless they are told apart here. The first is a
    /// finding and should be kept forever; the second is a failure and
    /// should be tried again while iOS still has the history. Storing a
    /// failure as a finding loses the walk just as surely as not asking.
    enum Answer {
        /// iOS answered. It may have answered with nothing, which is
        /// itself worth knowing.
        case answered(GapWitness)
        /// The query failed, the hardware is absent, or permission was
        /// refused. Nothing is known and it is worth asking again.
        case couldNotAsk(GapWitness)
    }

    func witness(for gap: Gap) async -> Answer {
        let from = Date(timeIntervalSince1970: gap.start)
        let to = Date(timeIntervalSince1970: gap.end)
        async let steps = countSteps(from: from, to: to)
        async let spells = activities(from: from, to: to)
        let (counted, told) = await (steps, spells)

        // The pedometer is the part that matters: without it there is no
        // evidence worth the name. The activity history failing on its
        // own is a thinner answer, not a missing one.
        let answered = counted.answered
        let witness = GapWitness(start: gap.start, end: gap.end,
                                 steps: counted.data?.steps, metres: counted.data?.metres,
                                 floorsUp: counted.data?.up, floorsDown: counted.data?.down,
                                 spells: told,
                                 asked: answered)
        return answered ? .answered(witness) : .couldNotAsk(witness)
    }

    private typealias Steps = (steps: Int, metres: Double?, up: Int?, down: Int?)

    private func countSteps(from: Date, to: Date)
        async -> (answered: Bool, data: Steps?) {
        guard Self.canCount else { return (false, nil) }
        return await withCheckedContinuation { continuation in
            pedometer.queryPedometerData(from: from, to: to) { data, error in
                // An error means iOS would not answer — permission, or a
                // query it could not serve. A nil body with no error is
                // an answer of nothing.
                if error != nil {
                    continuation.resume(returning: (false, nil))
                    return
                }
                guard let data else {
                    continuation.resume(returning: (true, nil))
                    return
                }
                continuation.resume(returning: (true, (
                    steps: data.numberOfSteps.intValue,
                    metres: data.distance?.doubleValue,
                    up: data.floorsAscended?.intValue,
                    down: data.floorsDescended?.intValue)))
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

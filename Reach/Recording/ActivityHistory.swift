import Foundation
import CoreMotion
import SwiftData
import ReachCore

/// Keeps Core Motion's account of what somebody was doing, so it outlives
/// iOS's own week of memory.
///
/// Two jobs. The first is to write down each change as it happens, which
/// costs nothing. The second is to back-fill: on every launch, ask for
/// whatever iOS still remembers and has not already been stored. The
/// second is the time-critical one — the window closes about a week after
/// the event and then the answer is gone, and without it a rebuilt map
/// cannot tell a drive from a walk.
@Observable
@MainActor
final class ActivityHistory {
    /// How far back iOS can be asked. It keeps about seven days; asking
    /// for a little less leaves room for the clock and the query itself.
    static let remembers: TimeInterval = 6.5 * 24 * 3600

    private let store: RecordingStore
    private let manager = CMMotionActivityManager()

    private(set) var spellsKept = 0
    private(set) var lastBackfill: Date?

    init(store: RecordingStore) {
        self.store = store
        refreshCount()
    }

    static var isUsable: Bool {
        guard CMMotionActivityManager.isActivityAvailable() else { return false }
        switch CMMotionActivityManager.authorizationStatus() {
        case .denied, .restricted: return false
        default: return true
        }
    }

    // MARK: Reading

    /// Everything known about a stretch of time, for the matcher to judge
    /// by. Low-confidence spells are stored but not handed out: Core
    /// Motion's own doubt is not evidence.
    func spells(from: Date, to: Date) -> [GapWitness.Spell] {
        var descriptor = FetchDescriptor<MotionSpellRecord>(
            predicate: #Predicate { $0.start >= from && $0.start <= to && $0.confident },
            sortBy: [SortDescriptor(\.start)])
        descriptor.fetchLimit = 20_000
        return ((try? store.context.fetch(descriptor)) ?? []).compactMap(\.spell)
    }

    func refreshCount() {
        let descriptor = FetchDescriptor<MotionSpellRecord>()
        spellsKept = (try? store.context.fetchCount(descriptor)) ?? 0
    }

    // MARK: Writing

    /// Asks iOS for everything it still remembers and stores what is new.
    ///
    /// Run at every launch, before anything slow. A failure is recorded
    /// and tried again next time rather than being written down as an
    /// absence of activity — the two are not the same, and storing the
    /// second over the first loses the week for good.
    func backfill(now: Date = Date()) async {
        guard Self.isUsable else {
            store.log("motion", "Core Motion cannot be asked, so no activity history "
                      + "was read — will try again", battery: nil, important: true)
            return
        }
        let earliest = now.addingTimeInterval(-Self.remembers)
        let mark = existingMark()
        // From whichever is later: the start of what iOS remembers, or the
        // end of what has already been stored.
        let from = max(earliest, mark?.latest ?? earliest)
        guard now.timeIntervalSince(from) > 60 else { return }

        switch await read(from: from, to: now) {
        case .failed:
            let mark = mark ?? newMark(earliest: from, latest: from)
            mark.lastFailure = now
            store.save()
            store.log("motion", "Could not read the activity history — will try again",
                      battery: nil, important: true)
        case .read(let activities):
            let added = keep(activities)
            let mark = mark ?? newMark(earliest: from, latest: now)
            mark.earliest = min(mark.earliest, from)
            mark.latest = now
            mark.lastFailure = nil
            store.save()
            refreshCount()
            lastBackfill = now
            if added > 0 {
                store.log("motion", "Kept \(added) activity period"
                          + (added == 1 ? "" : "s") + " from the phone's own history",
                          battery: nil, important: true)
            }
        }
    }

    /// Writes down one change as it happens.
    func note(_ kind: MotionKind, confident: Bool, at when: Date) {
        let record = MotionSpellRecord(start: when, seconds: 0, kind: kind,
                                       confident: confident)
        // Close off whatever was running before.
        if let previous = mostRecent(before: when), previous.seconds == 0 {
            previous.seconds = max(0, when.timeIntervalSince(previous.start))
        }
        store.context.insert(record)
        store.save()
        refreshCount()
    }

    private enum Answer {
        case read([CMMotionActivity])
        case failed
    }

    private func read(from: Date, to: Date) async -> Answer {
        await withCheckedContinuation { continuation in
            manager.queryActivityStarting(from: from, to: to, to: .main) { activities, error in
                if error != nil {
                    continuation.resume(returning: .failed)
                    return
                }
                continuation.resume(returning: .read(activities ?? []))
            }
        }
    }

    /// Turns Core Motion's stream of changes into spells with durations.
    private func keep(_ activities: [CMMotionActivity]) -> Int {
        let ordered = activities.sorted { $0.startDate < $1.startDate }
        var added = 0
        for (index, activity) in ordered.enumerated() {
            let kind = MotionKind.classify(stationary: activity.stationary,
                                           walking: activity.walking,
                                           running: activity.running,
                                           cycling: activity.cycling,
                                           automotive: activity.automotive)
            let ends = index + 1 < ordered.count
                ? ordered[index + 1].startDate
                : activity.startDate
            let seconds = max(0, ends.timeIntervalSince(activity.startDate))
            guard seconds > 0 else { continue }
            let record = MotionSpellRecord(start: activity.startDate, seconds: seconds,
                                           kind: kind,
                                           confident: activity.confidence != .low)
            // Unique on start and kind, so reading the same week twice
            // stores it once.
            guard !alreadyKept(record.id) else { continue }
            store.context.insert(record)
            added += 1
        }
        return added
    }

    private func alreadyKept(_ id: String) -> Bool {
        var descriptor = FetchDescriptor<MotionSpellRecord>(
            predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return ((try? store.context.fetchCount(descriptor)) ?? 0) > 0
    }

    private func mostRecent(before when: Date) -> MotionSpellRecord? {
        var descriptor = FetchDescriptor<MotionSpellRecord>(
            predicate: #Predicate { $0.start < when },
            sortBy: [SortDescriptor(\.start, order: .reverse)])
        descriptor.fetchLimit = 1
        return (try? store.context.fetch(descriptor))?.first
    }

    private func existingMark() -> MotionHistoryMark? {
        var descriptor = FetchDescriptor<MotionHistoryMark>()
        descriptor.fetchLimit = 1
        return (try? store.context.fetch(descriptor))?.first
    }

    private func newMark(earliest: Date, latest: Date) -> MotionHistoryMark {
        let mark = MotionHistoryMark(earliest: earliest, latest: latest)
        store.context.insert(mark)
        return mark
    }

    /// One line for Settings.
    func describedBriefly() -> String {
        guard spellsKept > 0 else {
            return Self.isUsable ? "None yet" : "Motion & Fitness is off"
        }
        return "\(spellsKept) activity periods kept"
    }
}

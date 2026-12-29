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
    /// How far back to look for a spell that might still overlap the
    /// window being asked about. A drive can be long; a day is beyond
    /// anything Core Motion reports as one activity.
    static let longestSpell: TimeInterval = 24 * 3600
    /// How stale the last sign of life may be before a gap counts as the
    /// app having been away rather than merely between ticks.
    static let stillWatching: TimeInterval = 360
    /// When the app was last known to be running, used to decide how far
    /// an unfinished spell may be taken to continue.
    var lastAlive: (() -> Date?)?
    /// The earliest moment whose evidence changed in the last backfill.
    ///
    /// Evidence arrives late. A walk the app skipped because nothing could
    /// yet say whether it was a walk or a bus stays skipped forever unless
    /// something notices that the answer has since arrived, because
    /// matching only ever moves forwards from the last fix it settled.
    /// This is how far back it has to go.
    private(set) var earliestEvidenceChange: Date?

    func forgetEvidenceChange() { earliestEvidenceChange = nil }

    /// Extends the activity in progress to now, as the app watches it.
    ///
    /// Called from the recorder's heartbeat. Without it an activity has no
    /// recorded extent until the next one begins, so an app that stops in
    /// the middle of a long walk leaves behind a record that cannot say how
    /// much of that walk it saw.
    func keepAlive(now: Date = Date()) {
        guard let current = mostRecent(before: now.addingTimeInterval(1)) else { return }
        let seen = now.timeIntervalSince(current.start)
        guard seen > 0 else { return }
        // Only ever grows, and only over time the app was running for.
        if current.seconds < seen, seen - current.seconds <= Self.stillWatching {
            current.seconds = seen
        }
    }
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
    /// Everything that overlaps the window, not everything that starts
    /// inside it.
    ///
    /// A spell is a span, and asking for the spans that begin inside an
    /// hour misses the drive that began before it and was still going. The
    /// drive is exactly the one that matters, because a window read that
    /// way would show no vehicle and the whole hour would count as walking.
    func spells(from: Date, to: Date, now: Date = Date()) -> [GapWitness.Spell] {
        let lookBack = from.addingTimeInterval(-Self.longestSpell)
        var descriptor = FetchDescriptor<MotionSpellRecord>(
            predicate: #Predicate { $0.start >= lookBack && $0.start <= to && $0.confident },
            sortBy: [SortDescriptor(\.start)])
        descriptor.fetchLimit = 20_000
        let records = (try? store.context.fetch(descriptor)) ?? []
        let newest = records.last

        var spans: [(kind: MotionKind, from: Date, to: Date)] = []
        for record in records {
            guard let kind = MotionKind(rawValue: record.kind) else { continue }
            guard let ends = endOf(record, isNewest: record === newest, now: now) else { continue }
            spans.append((kind, record.start, ends))
        }
        // No two spells may claim the same seconds: a walk and a drive
        // cannot both be true at once, and whichever started later is the
        // better account of the time they share.
        for index in spans.indices.dropLast() where spans[index].to > spans[index + 1].from {
            spans[index].to = spans[index + 1].from
        }

        var result: [GapWitness.Spell] = []
        for span in spans {
            let begins = max(span.from, from)
            let finishes = min(span.to, to)
            guard finishes > begins else { continue }
            result.append(GapWitness.Spell(kind: span.kind,
                                           start: begins.timeIntervalSince1970,
                                           seconds: finishes.timeIntervalSince(begins)))
        }
        return result
    }

    /// Where a stored spell ends, or nil when that is not known.
    ///
    /// A spell with no duration is one that had not finished when it was
    /// written down. If it is the newest thing on record it is still
    /// running, but only for as long as the app was there to see it: the
    /// moment the app stopped, it stopped knowing. Extending it past that
    /// would be filling in time nobody observed, which is how an old drive
    /// ends up claiming a whole evening. Anything older than the newest
    /// record was left open by an app that went away, and its extent is
    /// simply unknown.
    private func endOf(_ record: MotionSpellRecord, isNewest: Bool, now: Date) -> Date? {
        if record.seconds > 0 { return record.start.addingTimeInterval(record.seconds) }
        guard isNewest else { return nil }
        let lastSeen = lastAlive?() ?? now
        let ends = min(now, max(lastSeen, record.start))
        return ends > record.start ? ends : nil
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
            let (added, repaired) = keep(activities)
            let mark = mark ?? newMark(earliest: from, latest: now)
            mark.earliest = min(mark.earliest, from)
            // The mark may only advance to the last activity whose end is
            // actually known. Moving it to `now` claimed everything up to
            // this moment as read, including the final activity that was
            // stored without a duration, so the next read started after it
            // and its real length was never learned.
            mark.latest = lastSettled(among: activities) ?? mark.latest
            mark.lastFailure = nil
            store.save()
            refreshCount()
            lastBackfill = now
            if added > 0 || repaired > 0 {
                var line = "Kept \(added) activity period" + (added == 1 ? "" : "s")
                if repaired > 0 { line += ", and filled in \(repaired) left unfinished" }
                store.log("motion", line + " from the phone's own history",
                          battery: nil, important: true)
            }
        }
    }

    /// Writes down one change as it happens.
    func note(_ kind: MotionKind, confident: Bool, at when: Date) {
        let record = MotionSpellRecord(start: when, seconds: 0, kind: kind,
                                       confident: confident)
        // Close off whatever was running before — but only across a gap
        // the app was plainly awake for. The last sign of life cannot help
        // here, because the heartbeat has just refreshed it to now; what
        // tells the two cases apart is how long the open record has been
        // open. A change that follows the one before it within a few
        // minutes is the app watching continuously. A record still open
        // from hours ago belonged to a session that ended, and closing it
        // now would hand it every hour in between — hours nobody saw. An
        // "automotive" left open at bedtime would swallow the night and
        // black out the next morning's walk.
        //
        // Left open, its extent is simply unknown, and `endOf` lets no
        // record but the newest claim time on an unknown extent. Long
        // activities do not depend on this: `keepAlive` extends the open
        // record as the app watches it, so by the time anything closes it,
        // it already holds the seconds that were actually observed.
        if let previous = mostRecent(before: when), previous.seconds == 0 {
            let open = when.timeIntervalSince(previous.start)
            if open > 0, open <= Self.stillWatching { previous.seconds = open }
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
    /// Stores what iOS remembers, and corrects what was stored before.
    ///
    /// Three things went wrong here and all three lost real activity. The
    /// last activity in a batch has no successor to end it, and dropping
    /// it for having no duration threw away the most recent thing the
    /// phone knew — usually the walk in progress. Skipping an id already
    /// stored meant a record written live, with no duration yet, kept that
    /// duration forever even once iOS could say what it really was. And
    /// where a live record and the phone's own history disagree, the
    /// phone's history is the better evidence and should win.
    private func keep(_ activities: [CMMotionActivity]) -> (added: Int, repaired: Int) {
        let ordered = activities.sorted { $0.startDate < $1.startDate }
        var added = 0, repaired = 0
        for (index, activity) in ordered.enumerated() {
            let kind = MotionKind.classify(stationary: activity.stationary,
                                           walking: activity.walking,
                                           running: activity.running,
                                           cycling: activity.cycling,
                                           automotive: activity.automotive)
            let isLast = index + 1 == ordered.count
            // Only a successor can say when an activity ended. The last one
            // has none yet, so it is stored open and finished on a later
            // read rather than being thrown away.
            let seconds = isLast
                ? 0
                : max(0, ordered[index + 1].startDate.timeIntervalSince(activity.startDate))
            guard seconds > 0 || isLast else { continue }
            let confident = activity.confidence != .low
            let record = MotionSpellRecord(start: activity.startDate, seconds: seconds,
                                           kind: kind, confident: confident)
            if let existing = stored(record.id) {
                // iOS has the better evidence: take its duration over a
                // live guess, but never overwrite a known duration with
                // the nothing that an unfinished activity carries.
                if seconds > 0, existing.seconds != seconds {
                    existing.seconds = seconds
                    repaired += 1
                    noteChange(at: activity.startDate)
                }
                existing.confident = confident
                continue
            }
            store.context.insert(record)
            added += 1
            noteChange(at: activity.startDate)
        }
        clipOverlaps(around: ordered.first?.startDate)
        return (added, repaired)
    }

    /// No spell may run into the start of the next one.
    ///
    /// A record written live and left open, then closed from the app's own
    /// last sign of life, can reach past an activity iOS reported after
    /// it. Two spells claiming the same seconds make a walk and a drive
    /// both true at once, so the earlier one is cut back to where the
    /// later one begins. Nothing is extended here, only shortened.
    private func clipOverlaps(around when: Date?) {
        guard let when else { return }
        let from = when.addingTimeInterval(-Self.longestSpell)
        var descriptor = FetchDescriptor<MotionSpellRecord>(
            predicate: #Predicate { $0.start >= from },
            sortBy: [SortDescriptor(\.start)])
        descriptor.fetchLimit = 20_000
        let records = (try? store.context.fetch(descriptor)) ?? []
        for (a, b) in zip(records, records.dropFirst()) where a.seconds > 0 {
            let ends = a.start.addingTimeInterval(a.seconds)
            if ends > b.start {
                a.seconds = max(0, b.start.timeIntervalSince(a.start))
            }
        }
    }

    /// The start of the last activity in a batch, which is the furthest
    /// point whose history is fully known: everything before it has a
    /// successor to end it, and it does not.
    private func lastSettled(among activities: [CMMotionActivity]) -> Date? {
        activities.map(\.startDate).max()
    }

    private func noteChange(at when: Date) {
        earliestEvidenceChange = min(earliestEvidenceChange ?? when, when)
    }

    private func stored(_ id: String) -> MotionSpellRecord? {
        var descriptor = FetchDescriptor<MotionSpellRecord>(
            predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return (try? store.context.fetch(descriptor))?.first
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

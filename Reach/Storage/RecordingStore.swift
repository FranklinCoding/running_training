import Foundation
import SwiftData
import ReachCore
import os

/// Writes recorded fixes and explored cells to SwiftData.
@MainActor
final class RecordingStore {
    private static let logger = Logger(subsystem: "Reach", category: "Store")
    /// Flush buffered fixes after this many, or this many seconds,
    /// whichever comes first.
    ///
    /// These bound what a sudden death costs. At a fix a second the old
    /// pair — 120 fixes or 120 seconds — meant up to two minutes of
    /// walking held in memory and lost if the app was killed, which is a
    /// couple of blocks missing from the map with nothing to say why.
    /// Thirty seconds costs four times the writes while walking and
    /// nothing at all while still, since a flush with nothing in hand
    /// does nothing.
    private static let batchSize = 60
    private static let batchAge: Double = 30

    let context: ModelContext
    private var pending: [LocationSample] = []
    private var cells: [Int64: ExploredCell]?

    init(context: ModelContext) {
        self.context = context
    }

    // MARK: Fixes

    func append(_ sample: LocationSample) {
        pending.append(sample)
        if pending.count >= Self.batchSize || sample.timestamp - pending[0].timestamp >= Self.batchAge {
            flush()
        }
    }

    func flush() {
        if !pending.isEmpty {
            context.insert(PointBatch(samples: pending))
            pending.removeAll()
        }
        save()
    }

    /// The fixes that are in hand but not yet written, and nothing else.
    ///
    /// A read. The alternative — asking the recorder to write them so they
    /// could be fetched back — meant a batch of a few points saved every
    /// few seconds for as long as the map was open, so the stored record
    /// of a walk depended on whether anybody was looking at it.
    var unsaved: [LocationSample] { pending }

    func samples(since date: Date) -> [LocationSample] {
        let descriptor = FetchDescriptor<PointBatch>(predicate: #Predicate { $0.end >= date },
                                                     sortBy: [SortDescriptor(\.start)])
        let stored = (try? context.fetch(descriptor)) ?? []
        return stored.flatMap { $0.samples() }.filter { $0.timestamp >= date.timeIntervalSince1970 }
            + pending.filter { $0.timestamp >= date.timeIntervalSince1970 }
    }

    /// The stored fixes around one stretch of time, undecoded.
    ///
    /// A read, and the one that makes an old gap answerable: the questions
    /// used to be built from the last six and a half days of fixes, so a
    /// gap older than that had nothing to show even though its evidence was
    /// safe on disk. This asks for the hour or so either side of one gap
    /// instead of a week of everything, so a question about last month
    /// costs the same as a question about this morning.
    /// The day of the newest fix on record, if there is one.
    ///
    /// One row read, newest first, rather than a scan: a year of
    /// recording is tens of thousands of batches and this is asked on the
    /// way into a screen.
    func lastRecordedDay() -> Date? {
        if let newest = pending.map(\.timestamp).max() {
            return Calendar.current.startOfDay(for: Date(timeIntervalSince1970: newest))
        }
        var descriptor = FetchDescriptor<PointBatch>(
            sortBy: [SortDescriptor(\.end, order: .reverse)])
        descriptor.fetchLimit = 1
        guard let last = (try? context.fetch(descriptor))?.first else { return nil }
        return Calendar.current.startOfDay(for: last.end)
    }

    func payloads(from: Date, to: Date) -> (stored: [Data], unsaved: [LocationSample]) {
        let descriptor = FetchDescriptor<PointBatch>(
            predicate: #Predicate { $0.end >= from && $0.start <= to },
            sortBy: [SortDescriptor(\.start)])
        let batches = (try? context.fetch(descriptor)) ?? []
        let after = from.timeIntervalSince1970, before = to.timeIntervalSince1970
        return (batches.map(\.payload),
                pending.filter { $0.timestamp >= after && $0.timestamp <= before })
    }

    /// The stored fixes as they sit on disk, undecoded, with the ones not
    /// yet written.
    ///
    /// For work that wants to decode away from the main thread: bytes cross
    /// the boundary, no SwiftData object does.
    func payloads(since date: Date) -> (stored: [Data], unsaved: [LocationSample]) {
        let descriptor = FetchDescriptor<PointBatch>(predicate: #Predicate { $0.end >= date },
                                                     sortBy: [SortDescriptor(\.start)])
        let batches = (try? context.fetch(descriptor)) ?? []
        return (batches.map(\.payload),
                pending.filter { $0.timestamp >= date.timeIntervalSince1970 })
    }

    // MARK: Cells

    func allCells() -> [H3Cell] {
        loadCells().keys.map { H3Cell(bitPattern: $0) }
    }

    /// Records cell touches. Returns the cells explored for the first time.
    func record(_ touches: [CoverageTracer.Touch]) -> [H3Cell] {
        var known = loadCells()
        var firstTime: [H3Cell] = []
        for touch in touches {
            let id = Int64(bitPattern: touch.cell)
            let date = Date(timeIntervalSince1970: touch.timestamp)
            if let cell = known[id] {
                if CellVisitRule.countsAsNewPass(lastVisit: cell.lastVisited.timeIntervalSince1970, now: touch.timestamp) {
                    cell.passes += 1
                }
                cell.lastVisited = max(cell.lastVisited, date)
            } else {
                let cell = ExploredCell(cell: touch.cell, date: date)
                context.insert(cell)
                known[id] = cell
                firstTime.append(touch.cell)
            }
        }
        cells = known
        return firstTime
    }

    /// Swaps the whole explored set for a freshly computed one.
    ///
    /// One save, so there is no instant where the old cells are gone and
    /// the new ones are not yet there. The fixes are not involved: this
    /// only rewrites the summary of them.
    /// Returns whether the swap reached the disk. A failed save leaves the
    /// old cells in place and must not be reported as a rebuild.
    @discardableResult
    func replaceCells(with rebuilt: [Int64: (passes: Int, first: Double, last: Double)]) -> Bool {
        let existing = (try? context.fetch(FetchDescriptor<ExploredCell>())) ?? []
        for cell in existing where rebuilt[cell.cellID] == nil {
            context.delete(cell)
        }
        var byID = Dictionary(existing.map { ($0.cellID, $0) }, uniquingKeysWith: { a, _ in a })
        for (id, made) in rebuilt {
            let first = Date(timeIntervalSince1970: made.first)
            let last = Date(timeIntervalSince1970: made.last)
            if let cell = byID[id] {
                cell.passes = made.passes
                cell.firstVisited = first
                cell.lastVisited = last
            } else {
                let cell = ExploredCell(cell: H3Cell(bitPattern: id), date: first)
                cell.passes = made.passes
                cell.lastVisited = last
                context.insert(cell)
                byID[id] = cell
            }
        }
        cells = nil
        return save()
    }

    private func loadCells() -> [Int64: ExploredCell] {
        if let cells { return cells }
        let all = (try? context.fetch(FetchDescriptor<ExploredCell>())) ?? []
        let loaded = Dictionary(all.map { ($0.cellID, $0) }, uniquingKeysWith: { a, _ in a })
        cells = loaded
        return loaded
    }

    // MARK: Log

    /// How long an ordinary log line may sit unwritten.
    private static let logSaveAge: Double = 20
    private var lastLogSave = Date.distantPast

    /// Writes a line to the log.
    ///
    /// Inserting without saving was how the record of the app's last
    /// moments got lost: the lines that say what was happening just
    /// before it died are exactly the ones still sitting in memory when
    /// it does. Anything that matters is saved at once; the rest within
    /// twenty seconds.
    func log(_ kind: String, _ message: String, battery: Double?,
             important: Bool = false) {
        context.insert(RecorderLogEntry(kind: kind, message: message, battery: battery))
        Self.logger.info("\(kind, privacy: .public): \(message, privacy: .public)")
        let now = Date()
        if important || now.timeIntervalSince(lastLogSave) >= Self.logSaveAge {
            lastLogSave = now
            save()
        }
    }

    func pruneLog(olderThan cutoff: Date) {
        do {
            try context.delete(model: RecorderLogEntry.self, where: #Predicate { $0.date < cutoff })
        } catch {
            Self.logger.error("Pruning the log failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Returns whether the store is on disk as the caller left it.
    ///
    /// Nothing to write counts as written. A caller that marks a long piece
    /// of work as finished needs to know the difference between that and a
    /// failure, because recording a rebuild as done when its save threw
    /// means the broken summary is never rebuilt again.
    @discardableResult
    func save() -> Bool {
        guard context.hasChanges else { return true }
        do {
            try context.save()
            return true
        } catch {
            Self.logger.error("Save failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}

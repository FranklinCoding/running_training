#if DEBUG
import Foundation
import Observation
import ReachCore
import SwiftData
import os

/// Test mode ("god mode"): fake histories to design and test screens against.
///
/// Debug builds only. The whole feature, including the way it is unlocked,
/// is inside `#if DEBUG`, so it does not exist in a Release build. App Review
/// guideline 2.3.1 forbids hidden features in a shipped app.
///
/// Everything it generates goes into its own SwiftData store, in its own file.
/// Real recording keeps writing to the real store the whole time, so turning
/// test mode on cannot touch, overwrite or delete a single real fix.
@Observable
@MainActor
final class TestModeController {
    private static let logger = Logger(subsystem: "Reach", category: "TestMode")
    private static let unlockedKey = "testModeUnlocked"
    private static let onKey = "testModeOn"
    /// The code typed after seven taps on the version number.
    static let unlockCode = "BODEGA"

    /// Whether the panel is reachable from Settings at all.
    private(set) var isUnlocked: Bool
    /// Whether the app is currently showing test data instead of real data.
    private(set) var isOn: Bool
    /// Replaced wholesale when test data is cleared, so the map drops the old hexagons.
    private(set) var coverage: CoverageModel
    private(set) var activity: Activity?

    struct Activity: Equatable {
        var label: String
        var fraction: Double?
    }

    @ObservationIgnored private(set) var container: ModelContainer
    @ObservationIgnored private(set) var store: RecordingStore
    /// The gap keeper over the test store, so the gap questions can be seen
    /// over generated walks.
    @ObservationIgnored private(set) lazy var gaps = GapKeeper(store: store)
    @ObservationIgnored private var job: Task<Void, Never>?

    /// Where the test database lives. A separate file in Application Support,
    /// deliberately beside the real one rather than inside it.
    static var storeURL: URL {
        URL.applicationSupportDirectory.appending(path: "TestMode.store")
    }

    init() {
        // A broken or unreadable test store must never stop the app launching,
        // and must never be papered over by falling back to the real one.
        // Memory is the safe fallback: test data is disposable by definition.
        // The same models the real store holds. Test mode exists to run the
        // real code paths against known data, and a store missing a model
        // cannot do that: gap records had nowhere to be written, so the gap
        // questions could never appear over generated walks however the
        // data was built.
        let models: [any PersistentModel.Type] = [
            PointBatch.self, ExploredCell.self, RecorderLogEntry.self,
            GapRecord.self, MotionSpellRecord.self, MotionHistoryMark.self,
        ]
        let schema = Schema(models)
        if let onDisk = try? ModelContainer(for: schema,
                                            configurations: ModelConfiguration("TestMode", schema: schema,
                                                                               url: Self.storeURL)) {
            container = onDisk
        } else {
            Self.logger.error("Test store unavailable; using an in-memory one for this launch")
            container = try! ModelContainer(for: schema,
                                            configurations: ModelConfiguration(schema: schema,
                                                                               isStoredInMemoryOnly: true))
        }
        let store = RecordingStore(context: ModelContext(container))
        self.store = store
        coverage = CoverageModel(cells: store.allCells())
        isUnlocked = UserDefaults.standard.bool(forKey: Self.unlockedKey)
        isOn = UserDefaults.standard.bool(forKey: Self.onKey)
    }

    var isBusy: Bool { activity != nil }

    /// Rough size of the test history, for the panel.
    var cellCount: Int { coverage.cellCount }

    /// Bumped whenever the test store's contents change: a preset built, a
    /// path drawn, the data cleared. Anything reading the test store has to
    /// read it again — the store object itself is replaced when it is
    /// emptied, so a model holding the old one is holding a store that is
    /// no longer the one test mode is writing to.
    private(set) var dataRevision = 0

    // MARK: Unlocking

    @discardableResult
    func unlock(withCode code: String) -> Bool {
        let typed = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard typed == Self.unlockCode else { return false }
        isUnlocked = true
        UserDefaults.standard.set(true, forKey: Self.unlockedKey)
        return true
    }

    func lock() {
        setOn(false)
        isUnlocked = false
        UserDefaults.standard.set(false, forKey: Self.unlockedKey)
    }

    func setOn(_ on: Bool) {
        guard isUnlocked || !on else { return }
        isOn = on
        UserDefaults.standard.set(on, forKey: Self.onKey)
    }

    // MARK: Generating

    /// Builds a preset straight from a launch argument, so screenshots can
    /// be taken of a known dataset without driving the UI. Debug builds
    /// only, like the rest of test mode, and it touches only the test
    /// store.
    func applyFromLaunchArgument() {
        guard let name = UserDefaults.standard.string(forKey: "buildPreset"),
              let preset = TestPreset(rawValue: name) else { return }
        isOn = true
        UserDefaults.standard.set(true, forKey: Self.onKey)
        if UserDefaults.standard.bool(forKey: "buildWithGaps") {
            applyWithGaps(preset)
        } else {
            apply(preset)
        }
    }

    /// Replaces the test history with a preset. Real data is untouched.
    func apply(_ preset: TestPreset) {
        run(label: "Building \(preset.title.lowercased())") { [self] report in
            clearStoreContents()
            // The real network, so every generated walk is on a street or
            // a path a person could use, with GPS error put back on top.
            // Reading it takes a couple of seconds, which is why it happens
            // here and off the main thread.
            let network = await Task.detached(priority: .userInitiated) {
                CityNetwork.load()
            }.value
            let outings = preset.outings(endingOn: Date(), network: network)
            guard !outings.isEmpty else { return }
            await ingest(outings, report: report)
        }
    }

    /// Builds a preset with gaps cut into some of its walks, and a record
    /// of each gap as the phone would have remembered it.
    ///
    /// For looking at the gap questions, which otherwise cannot be seen
    /// without waiting for a real walk to lose its signal. The fixes are
    /// dropped from the middle of a walk and a witness is written from what
    /// was dropped — the steps and the distance a pedometer would have
    /// counted over that stretch, which is exactly the evidence iOS keeps
    /// and this app copies while it still can.
    ///
    /// Test store only, like everything else here. Real recording never
    /// reaches this code and real fixes are never removed.
    func applyWithGaps(_ preset: TestPreset) {
        run(label: "Building \(preset.title.lowercased()) with gaps") { [self] report in
            clearStoreContents()
            let network = await Task.detached(priority: .userInitiated) {
                CityNetwork.load()
            }.value
            let outings = preset.outings(endingOn: Date(), network: network)
            guard !outings.isEmpty else { return }

            // Cut four minutes out of the middle of the most recent walks,
            // which are the ones whose activity history would still be
            // within reach on a real phone.
            var kept: [LocationSample] = []
            var cuts: [(start: Double, end: Double, metres: Double)] = []
            let ordered = outings.flatMap(\.samples).sorted { $0.timestamp < $1.timestamp }
            let reachable = Date().timeIntervalSince1970 - MotionWitness.remembers
            let firstRecent = ordered.firstIndex { $0.timestamp > reachable } ?? ordered.count
            // Four cut points spread across the recent slice, rather than
            // every so many fixes: how many fixes a preset leaves inside the
            // week iOS remembers depends on the preset, and a stride that
            // suits one of them makes no cuts at all in another.
            let recent = ordered.count - firstRecent
            var wanted = Set<Int>()
            if recent > 40 {
                for which in 1...4 {
                    wanted.insert(firstRecent + recent * which / 5)
                }
            }
            var index = 0
            while index < ordered.count {
                let sample = ordered[index]
                guard wanted.contains(index) else {
                    kept.append(sample)
                    index += 1
                    continue
                }
                // Drop everything for four minutes, measuring the ground it
                // covered on the way past.
                let from = sample.timestamp
                var metres = 0.0
                var previous = sample
                var at = index
                while at < ordered.count, ordered[at].timestamp - from < 240 {
                    metres += Geo.distance(previous.coordinate, ordered[at].coordinate)
                    previous = ordered[at]
                    at += 1
                }
                guard at < ordered.count, metres > 80 else {
                    kept.append(sample)
                    index += 1
                    continue
                }
                cuts.append((from, ordered[at].timestamp, metres))
                index = at
            }

            await ingest(kept, pacing: .instant, report: report)
            writeGapRecords(cuts: cuts)
        }
    }

    /// Writes the evidence for each gap now in the store, as `GapKeeper`
    /// would have had it from the phone.
    ///
    /// Read back rather than predicted. The fixes either side of a cut go
    /// through the same filter every other fix does, and one of them being
    /// dropped moves the gap by a second — enough for a name worked out
    /// beforehand to point at nothing.
    private func writeGapRecords(cuts: [(start: Double, end: Double, metres: Double)] = []) {
        let samples = store.samples(since: Date(timeIntervalSinceNow: -MotionWitness.remembers))
        let encoder = JSONEncoder()
        for gap in GapFinder.gaps(in: samples) {
            // What a pedometer would have counted: the ground the cut
            // actually covered, which was measured when it was made.
            //
            // Not the straight line between the two ends with a fifth added
            // on. A walk that turns a corner covers half as much again as
            // the line across it, and a walk that goes round a block covers
            // several times it — so a witness worked out that way described
            // somebody who had walked a fraction of the distance in the time,
            // at a pace nobody walks, and the suggester refused every route
            // for it. Which is correct of the suggester, and left the screen
            // with nothing to show.
            let measured = cuts.min { abs($0.start - gap.start) < abs($1.start - gap.start) }
            let metres = (measured.map { abs($0.start - gap.start) <= 5 ? $0.metres : nil }
                          ?? nil) ?? gap.crow * 1.2
            let witness = GapWitness(
                start: gap.start, end: gap.end,
                steps: Int(metres * 1.38), metres: metres,
                spells: [.init(kind: .walking, start: gap.start,
                               seconds: gap.seconds)])
            guard let data = try? encoder.encode(witness) else { continue }
            let record = GapRecord(id: gap.id,
                                   start: Date(timeIntervalSince1970: gap.start),
                                   end: Date(timeIntervalSince1970: gap.end),
                                   witness: data)
            record.answered = true
            store.context.insert(record)
        }
        try? store.context.save()
    }

    /// Plays a drawn path. `speed` is how fast to feed fixes in: the fix
    /// timestamps always come from `start`, whatever the playback rate.
    func play(path: [GeoCoordinate], mode: TravelMode, start: Date, speed: PlaybackSpeed) {
        guard path.count > 1 else { return }
        run(label: "Walking the path") { [self] report in
            let samples = SyntheticWalk.samples(along: path, mode: mode, startingAt: start)
            await ingest(samples, pacing: speed, report: report)
        }
    }

    /// Everything in the test store, gone. Real recording is unaffected.
    func clearTestData() {
        run(label: "Clearing test data") { [self] _ in
            clearStoreContents()
        }
    }

    func cancel() {
        job?.cancel()
    }

    // MARK: Plumbing

    private func run(label: String, _ work: @escaping @MainActor (@MainActor (Double) -> Void) async -> Void) {
        guard job == nil else { return }
        activity = Activity(label: label, fraction: 0)
        job = Task { @MainActor [weak self] in
            await work { fraction in
                self?.activity = Activity(label: label, fraction: fraction)
            }
            self?.store.flush()
            self?.dataRevision += 1
            self?.activity = nil
            self?.job = nil
        }
    }

    private func ingest(_ outings: [Outing], report: @MainActor (Double) -> Void) async {
        let total = max(1, outings.count)
        for (index, outing) in outings.enumerated() {
            if Task.isCancelled { return }
            // Each outing is a separate trip: never trace a line from the end
            // of one to the start of the next.
            await ingest(outing.samples, pacing: .instant, report: { _ in }, startsNewTrip: true)
            report(Double(index + 1) / Double(total))
            await Task.yield()
        }
    }

    private func ingest(_ samples: [LocationSample],
                        pacing: PlaybackSpeed,
                        report: @MainActor (Double) -> Void,
                        startsNewTrip: Bool = true) async {
        guard !samples.isEmpty else { return }
        if startsNewTrip {
            tracer.breakTrace()
            filter.reset()
        }

        let total = Double(samples.count)
        var previous: Double?
        for (index, sample) in samples.enumerated() {
            if Task.isCancelled { break }

            if let divisor = pacing.divisor, let last = previous {
                let wait = (sample.timestamp - last) / divisor
                if wait > 0.001 {
                    try? await Task.sleep(nanoseconds: UInt64(min(wait, 2) * 1_000_000_000))
                }
            }
            previous = sample.timestamp

            // The real filter, the real tracer, the real store.
            guard filter.accept(sample) else { continue }
            store.append(sample)
            let touches = tracer.add(sample)
            if !touches.isEmpty {
                coverage.add(store.record(touches))
            }

            if index % 500 == 0 {
                report(Double(index) / total)
                await Task.yield()
            }
        }
        report(1)
        store.flush()
    }

    @ObservationIgnored private var filter = PointFilter()
    @ObservationIgnored private var tracer = CoverageTracer()

    /// Empties the test store and resets what the map is showing.
    private func clearStoreContents() {
        let context = store.context
        do {
            try context.delete(model: PointBatch.self)
            try context.delete(model: ExploredCell.self)
            try context.delete(model: RecorderLogEntry.self)
            // Gap records belong to the fixes they sit between, so they go
            // with them: a question about a walk that no longer exists has
            // nothing left to answer.
            try context.delete(model: GapRecord.self)
            try context.save()
        } catch {
            Self.logger.error("Clearing test data failed: \(error.localizedDescription, privacy: .public)")
        }
        // A fresh store and coverage model, so no stale hexagons or cached
        // cells survive into the next preset.
        store = RecordingStore(context: ModelContext(container))
        coverage = CoverageModel(cells: [])
        dataRevision += 1
        filter = PointFilter()
        tracer = CoverageTracer()
    }
}

/// How fast to feed generated fixes in. Only affects what you watch happen;
/// the timestamps written are the same either way.
enum PlaybackSpeed: String, CaseIterable, Identifiable {
    case realTime = "1x"
    case fast = "20x"
    case instant = "Instantly"

    var id: String { rawValue }

    var divisor: Double? {
        switch self {
        case .realTime: return 1
        case .fast: return 20
        case .instant: return nil
        }
    }
}
#endif

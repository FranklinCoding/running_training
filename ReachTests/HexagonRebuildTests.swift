import XCTest
import SwiftData
@testable import Reach
import ReachCore

/// Rebuilding the explored hexagons from the saved fixes.
///
/// The hexagons are the figures on the You page, and they were the one
/// summary nothing ever recomputed: a ride recorded before riding was
/// excluded stayed in the totals forever, and improving the rules changed
/// nothing about it.
final class HexagonRebuildTests: XCTestCase {
    @MainActor
    private func store() throws -> RecordingStore {
        let container = try ModelContainer(
            for: PointBatch.self, ExploredCell.self, RecorderLogEntry.self, GapRecord.self,
            MotionSpellRecord.self, MotionHistoryMark.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        return RecordingStore(context: ModelContext(container))
    }

    private let start = 1_700_000_000.0

    /// Walks north from Barclays, then drives east, with motion evidence
    /// for both.
    @MainActor
    private func record(into store: RecordingStore) -> (walked: Int, total: Int) {
        var time = start
        var latitude = 40.6815
        let longitude = -73.9771
        var walked = 0
        for _ in 0..<400 {
            store.append(LocationSample(timestamp: time, latitude: latitude,
                                        longitude: longitude, horizontalAccuracy: 8,
                                        speed: 1.35, course: -1))
            latitude += 1.35 / StreetNetwork.metresPerDegree
            time += 1
            walked += 1
        }
        var east = longitude
        for _ in 0..<400 {
            store.append(LocationSample(timestamp: time, latitude: latitude,
                                        longitude: east, horizontalAccuracy: 12,
                                        speed: 12, course: -1))
            east += 12 / (StreetNetwork.metresPerDegree * StreetNetwork.longitudeScale)
            time += 1
        }
        store.flush()

        store.context.insert(MotionSpellRecord(start: Date(timeIntervalSince1970: start),
                                              seconds: 400, kind: .walking, confident: true))
        store.context.insert(MotionSpellRecord(start: Date(timeIntervalSince1970: start + 400),
                                              seconds: 400, kind: .automotive, confident: true))
        store.save()
        return (walked, 800)
    }

    @MainActor
    func testTheRideIsDroppedAndTheWalkIsKept() async throws {
        let store = try store()
        let counts = record(into: store)

        // What the old build left behind: every fix counted, ride included.
        var tracer = CoverageTracer()
        var everything: [CoverageTracer.Touch] = []
        for sample in store.samples(since: .distantPast) {
            everything.append(contentsOf: tracer.add(sample))
        }
        _ = store.record(everything)
        store.save()
        let before = Set(store.allCells())
        XCTAssertGreaterThan(before.count, 0, "the old totals include the ride")

        // What the walk alone touches.
        var walkTracer = CoverageTracer()
        var walkOnly: [H3Cell] = []
        for sample in store.samples(since: .distantPast)
        where sample.timestamp < start + 400 {
            walkOnly.append(contentsOf: walkTracer.add(sample).map(\.cell))
        }
        let walkCells = Set(walkOnly)

        let history = ActivityHistory(store: store)
        let defaults = UserDefaults(suiteName: "rebuild-test")!
        defaults.removePersistentDomain(forName: "rebuild-test")
        let done = await HexagonRebuild(store: store, history: history)
            .run(now: Date(timeIntervalSince1970: start + 1_000), defaults: defaults,
                 oncePerLaunch: false)
        XCTAssertTrue(done, "the swap reached the disk")

        let after = Set(store.allCells())
        XCTAssertFalse(after.isEmpty, "the walk is still there")
        XCTAssertTrue(after.isSubset(of: walkCells),
                      "nothing is lit that the walk did not touch")
        XCTAssertLessThan(after.count, before.count,
                          "the ride's hexagons are gone from the totals")

        // The record itself is untouched: a summary was rebuilt, not data.
        XCTAssertEqual(store.samples(since: .distantPast).count, counts.total,
                       "every recorded fix survives the rebuild")
    }

    /// It runs once per rules change, not on every launch.
    @MainActor
    func testItRunsOncePerRulesChange() async throws {
        let defaults = UserDefaults(suiteName: "rebuild-once")!
        defaults.removePersistentDomain(forName: "rebuild-once")
        XCTAssertTrue(HexagonRebuild.isNeeded(defaults))
        let store = try store()
        await HexagonRebuild(store: store, history: nil).run(defaults: defaults,
                                                             oncePerLaunch: false)
        XCTAssertFalse(HexagonRebuild.isNeeded(defaults), "not again until the rules move")
    }

    /// An empty database is not a reason to do anything, and not a reason
    /// to crash either.
    @MainActor
    func testNoFixesIsNotAProblem() async throws {
        let store = try store()
        let defaults = UserDefaults(suiteName: "rebuild-empty")!
        defaults.removePersistentDomain(forName: "rebuild-empty")
        await HexagonRebuild(store: store, history: nil).run(defaults: defaults,
                                                             oncePerLaunch: false)
        XCTAssertTrue(store.allCells().isEmpty)
    }
}

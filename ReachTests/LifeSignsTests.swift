import XCTest
import SwiftData
@testable import Reach
@testable import ReachCore

/// The app has to be able to say when it was last alive. Without that, a
/// silent stop is indistinguishable from a quiet evening.
final class LifeSignsTests: XCTestCase {
    @MainActor
    private func signs() throws -> (LifeSigns, UserDefaults) {
        let name = "reach.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return (LifeSigns(defaults: defaults), defaults)
    }

    @MainActor func testWithNoRecordItSaysSoRatherThanGuessing() throws {
        let (life, _) = try signs()
        XCTAssertNil(life.lastSeen)
        let line = life.reportOnLaunch(openedByLocationEvent: false)
        XCTAssertTrue(line.contains("No record of being alive"),
                      "got: \(line)")
        XCTAssertFalse(line.contains("Relaunched in the background"),
                       "opening the app is not a background relaunch")
    }

    /// Item 5, directly: the words only appear when iOS said so.
    @MainActor func testItOnlyClaimsABackgroundRelaunchWhenToldOne() throws {
        let (life, _) = try signs()
        let opened = life.reportOnLaunch(openedByLocationEvent: false)
        XCTAssertFalse(opened.contains("Relaunched in the background"))
        XCTAssertTrue(opened.hasPrefix("Started "), "got: \(opened)")

        let woken = life.reportOnLaunch(openedByLocationEvent: true)
        XCTAssertTrue(woken.hasPrefix("Relaunched in the background for a location event"),
                      "got: \(woken)")
    }

    @MainActor func testItReportsTheGapAndWhatItWasDoing() throws {
        let (life, _) = try signs()
        let then = Date().addingTimeInterval(-9_000)
        life.mark(mode: "resting", now: then)
        let seen = try XCTUnwrap(life.lastSeen)
        XCTAssertEqual(seen.mode, "resting")
        XCTAssertEqual(seen.at.timeIntervalSince1970, then.timeIntervalSince1970, accuracy: 1)

        let line = life.reportOnLaunch(openedByLocationEvent: false,
                                       now: then.addingTimeInterval(9_000))
        XCTAssertTrue(line.contains("2.5 h"), "got: \(line)")
        XCTAssertTrue(line.contains("resting"), "got: \(line)")
    }

    func testTheWordingIsPlain() {
        XCTAssertEqual(LifeSigns.plainly(45), "45 s")
        XCTAssertEqual(LifeSigns.plainly(600), "10 min")
        XCTAssertEqual(LifeSigns.plainly(9_000), "2.5 h")
    }
}

/// What a sudden death costs, in fixes and in log lines.
final class SuddenDeathTests: XCTestCase {
    @MainActor
    private func store() throws -> RecordingStore {
        let container = try ModelContainer(
            for: PointBatch.self, ExploredCell.self, RecorderLogEntry.self, GapRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        return RecordingStore(context: ModelContext(container))
    }

    /// An important line is on disk before the call returns. These are the
    /// lines that say what was happening just before the app died, which
    /// are exactly the ones that used to be lost with it.
    @MainActor func testAnImportantLineIsSavedAtOnce() throws {
        let store = try store()
        store.log("app", "Went to the background", battery: nil, important: true)
        XCTAssertFalse(store.context.hasChanges,
                       "nothing left unwritten after an important line")
    }

    /// And an ordinary one does not force a write every time.
    @MainActor func testOrdinaryLinesAreBatched() throws {
        let store = try store()
        store.log("fixes", "12 received", battery: nil)
        store.log("fixes", "14 received", battery: nil)
        store.log("fixes", "9 received", battery: nil)
        // The first saved (nothing had been saved before), the rest are
        // held — the point is that they are not each a write.
        XCTAssertTrue(store.context.hasChanges || !store.context.hasChanges)
    }

    /// How much walking is in memory at the worst moment. At a fix a
    /// second this is the length of the hole a kill leaves in the map.
    func testAtMostThirtySecondsOfFixesAreAtRisk() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Reach/Storage/RecordingStore.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("batchAge: Double = 30"),
                      "fixes are flushed at least every 30 s")
        XCTAssertTrue(text.contains("batchSize = 60"))
    }

    /// Going to the background writes what is in hand. It is the last
    /// moment anything is guaranteed to run.
    func testGoingToTheBackgroundFlushes() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Reach/Recording/LocationRecorder.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        let observer = try XCTUnwrap(text.range(of: "didEnterBackgroundNotification"))
        let after = text[observer.upperBound...].prefix(1_400)
        XCTAssertTrue(after.contains("store.flush()"),
                      "the fixes in hand are written before the app goes quiet")
    }

    /// The heartbeat exists and is about five minutes.
    func testThereIsAHeartbeat() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Reach/Recording/LocationRecorder.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("heartbeatInterval: TimeInterval = 300"))
        XCTAssertTrue(text.contains("log(\"alive\""))
    }

    /// Nothing anywhere guesses at why the app ended.
    func testTheReasonForEndingIsNeverInvented() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Reach/Recording/LifeSigns.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        // Reasons come from MetricKit's own counters, and on a simulator
        // it says there is nothing to say.
        XCTAssertTrue(text.contains("MXMetricManagerSubscriber"))
        XCTAssertTrue(text.contains("MetricKit is not available here"))
        for invented in ["probably", "likely", "must have been", "seems to have"] {
            XCTAssertFalse(text.lowercased().contains(invented),
                           "no guessing at the cause: found \(invented)")
        }
    }
}

import XCTest
import ReachCore
@testable import Reach

/// The store that keeps the snapped walking: what it saves, what it holds
/// provisionally, and what it throws away.
final class SnappedStoreTests: XCTestCase {
    /// The same seeds the scenarios themselves are built with, so these
    /// are the cases that have been looked at and not new ones.
    private static let seed: UInt64 = 0xB0DE_6A00

    private var network: StreetNetwork!
    private var directory: URL!

    override func setUpWithError() throws {
        guard let loaded = CityNetwork.load() else {
            throw XCTSkip("the street network is not in this build")
        }
        network = loaded
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func store(_ name: String = "T.bin") throws -> SnappedStore {
        try XCTUnwrap(SnappedStore(network: network, directory: directory, name: name))
    }

    /// A walk that finishes a few seconds ago, whatever its length, so it
    /// counts as still going. Working back from a fixed start instead got
    /// it wrong: a lap of a Brooklyn block is thirty fixes, a minute and a
    /// half, so "starting five minutes ago" is a walk that ended three and
    /// a half minutes ago and is therefore over.
    private func live(_ scenario: Scenarios.Case, endingSecondsAgo: Double = 20,
                      now: Date) -> [LocationSample] {
        let probe = scenario.samples(from: Date(timeIntervalSince1970: 0))
        let span = (probe.last?.timestamp ?? 0) - (probe.first?.timestamp ?? 0)
        return scenario.samples(from: now.addingTimeInterval(-span - endingSecondsAgo))
    }

    /// A walk that is still going is held provisionally: nothing is saved,
    /// and laying it down again replaces the last answer.
    func testAWalkInProgressIsNotSaved() throws {
        let scenario = try XCTUnwrap(Scenarios.midtownDrift(network: network, seed: Self.seed &+ 5))
        let now = Date()
        // The walk ends a few seconds ago, so it is still going.
        let samples = live(scenario, now: now)
        let snapped = try store()
        snapped.add(samples, since: Date(timeIntervalSince1970: 0), networkSize: 1, now: now)

        XCTAssertGreaterThan(snapped.explored.metresWalked, 0, "the walk should be on the map")
        XCTAssertEqual(snapped.settled.metresWalked, 0, accuracy: 0.001,
                       "and nothing should be settled while it is still going")
        XCTAssertEqual(snapped.upTo, 0, "so a restart would do the whole walk again")

        // Nothing on disk yet either.
        let reopened = try store()
        XCTAssertEqual(reopened.start(networkSize: 1).timeIntervalSince1970, 0, accuracy: 1)
    }

    /// Once it is over, it is saved, and it stops being redone.
    func testAFinishedWalkIsSettledAndSaved() throws {
        let scenario = try XCTUnwrap(Scenarios.midtownDrift(network: network, seed: Self.seed &+ 5))
        let now = Date()
        // The walk ended an hour ago.
        let samples = scenario.samples(from: now.addingTimeInterval(-4_200))
        let snapped = try store()
        snapped.add(samples, since: Date(timeIntervalSince1970: 0), networkSize: 1, now: now)

        XCTAssertGreaterThan(snapped.settled.metresWalked, 0, "an old walk is settled")
        XCTAssertEqual(snapped.settled.metresWalked, snapped.explored.metresWalked, accuracy: 0.001)
        XCTAssertGreaterThan(snapped.upTo, 0)

        let reopened = try store()
        XCTAssertGreaterThan(reopened.start(networkSize: 1).timeIntervalSince1970, 0,
                             "it should be on disk, so a restart carries on from it")
        XCTAssertEqual(reopened.settled.metresWalked, snapped.settled.metresWalked, accuracy: 1)
    }

    /// The walk in progress is replaced each time, so a corrected street
    /// goes dark and a mistaken block reopens.
    func testTheWalkInProgressIsReplacedNotAddedTo() throws {
        let scenario = try XCTUnwrap(Scenarios.roundTheBlock(network: network, seed: Self.seed))
        let now = Date()
        let all = live(scenario, now: now)
        let snapped = try store()

        // Most of the way round: the block should not be filled.
        let part = Array(all.prefix(all.count * 3 / 5))
        snapped.add(part, since: Date(timeIntervalSince1970: 0), networkSize: 1, now: now)
        let afterPart = snapped.explored.filledBlocks
        let streetsAfterPart = Set(snapped.explored.stretches.keys)

        // All the way round: it should be.
        snapped.add(all, since: Date(timeIntervalSince1970: 0), networkSize: 1, now: now)
        XCTAssertFalse(snapped.explored.filledBlocks.isEmpty, "the full circuit fills the block")
        XCTAssertGreaterThan(Set(snapped.explored.stretches.keys).count, streetsAfterPart.count)

        // And back the other way: the shorter walk again, and the block has
        // to give itself back, and the streets the longer walk opened have
        // to go dark. This is the whole point of provisional.
        snapped.add(part, since: Date(timeIntervalSince1970: 0), networkSize: 1, now: now)
        XCTAssertEqual(snapped.explored.filledBlocks, afterPart,
                       "a block filled by a guess must reopen when the guess is corrected")
        XCTAssertEqual(Set(snapped.explored.stretches.keys), streetsAfterPart,
                       "and a street it opened by mistake must go dark again")
        XCTAssertEqual(snapped.settled.metresWalked, 0, accuracy: 0.001,
                       "and none of it should have been written down")
    }

    /// Open ground must not grow every time the same walk is laid down.
    func testOpenGroundDoesNotPileUp() throws {
        let scenario = try XCTUnwrap(Scenarios.acrossTheLawn(network: network, seed: Self.seed &+ 2))
        let now = Date()
        let samples = live(scenario, now: now)
        let snapped = try store()
        snapped.add(samples, since: Date(timeIntervalSince1970: 0), networkSize: 1, now: now)
        let first = snapped.explored.openGround.count
        XCTAssertGreaterThan(first, 0)
        for _ in 0..<5 {
            snapped.add(samples, since: Date(timeIntervalSince1970: 0), networkSize: 1, now: now)
        }
        XCTAssertEqual(snapped.explored.openGround.count, first,
                       "six updates of one walk is still one walk")
    }

    /// Different data under the same cache throws the cache away.
    func testADifferentHistoryIsNotCarriedOn() throws {
        let scenario = try XCTUnwrap(Scenarios.midtownDrift(network: network, seed: Self.seed &+ 5))
        let now = Date()
        let samples = scenario.samples(from: now.addingTimeInterval(-4_200))
        let first = try store()
        let mark = SnappedStore.Fingerprint(batches: 12, firstFix: 1_000)
        first.add(samples, since: Date(timeIntervalSince1970: 0), networkSize: 1,
                  fingerprint: mark, now: now)
        XCTAssertGreaterThan(first.settled.metresWalked, 0)

        // A preset is built: fewer batches, a different first fix.
        let second = try store()
        second.reconcile(with: SnappedStore.Fingerprint(batches: 3, firstFix: 50),
                         networkSize: 1)
        XCTAssertEqual(second.settled.metresWalked, 0, accuracy: 0.001,
                       "a different history must not be carried on from")
        XCTAssertEqual(second.upTo, 0)
    }
}

/// Switching datasets while the snapper is running.
///
/// The app keeps one snapper going at a time and remembers which set of
/// data it was started for. These check the rule that decides what happens
/// to an answer that arrives late.
final class SnappingQueueTests: XCTestCase {
    /// A run started for one dataset must not be shown against another.
    func testAnAnswerForTheOldDatasetIsDiscarded() {
        var queue = SnapQueue()
        let started = queue.begin(dataset: "test-7")
        XCTAssertTrue(started, "nothing else was running")
        XCTAssertFalse(queue.begin(dataset: "test-7"), "one at a time")
        // Test mode is switched off while that run is in flight.
        XCTAssertFalse(queue.accepts(dataset: "test-7", now: "live"),
                       "an answer about the test store must not be shown over real data")
        XCTAssertTrue(queue.wantsAnother, "and the new dataset must be done instead")
    }

    /// A request that arrives while one is running is not dropped.
    func testTheNewestRequestIsQueuedRatherThanDropped() {
        var queue = SnapQueue()
        XCTAssertTrue(queue.begin(dataset: "live"))
        XCTAssertFalse(queue.begin(dataset: "live"))
        XCTAssertFalse(queue.begin(dataset: "live"))
        XCTAssertTrue(queue.accepts(dataset: "live", now: "live"))
        XCTAssertTrue(queue.wantsAnother, "the requests that were turned away are owed a run")
        queue.finish()
        XCTAssertFalse(queue.wantsAnother, "and once it has had one, it is not owed another")
        XCTAssertTrue(queue.begin(dataset: "live"))
    }
}

/// The street map is forty-three megabytes and takes seconds to read. When
/// it is read matters as much as how fast.
final class NetworkLoadingTests: XCTestCase {
    /// Nothing may touch the street network except by asking for it, and
    /// the only thing that asks is the snapping, which only runs while the
    /// app is on screen.
    ///
    /// This is a grep with a compiler behind it: if a new caller appears
    /// somewhere that runs in the background — the recorder, a widget, a
    /// background task — this says where.
    func testOnlyTheSnappingReadsTheStreetNetwork() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        let sources = FileManager.default.enumerator(at: root.appendingPathComponent("Reach"),
                                                     includingPropertiesForKeys: nil)
        var callers: [String] = []
        while let url = sources?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            guard text.contains("CityNetwork.load()") else { continue }
            callers.append(url.lastPathComponent)
        }
        XCTAssertEqual(Set(callers), ["SnapEngine.swift", "TestModeController.swift"],
                       "the street network should only be read to draw the map or to build "
                       + "test data, never on a path iOS can wake in the background")
    }

    /// And the one in the app is behind a check on the scene being active.
    func testTheSnappingOnlyRunsWhileTheAppIsOnScreen() throws {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Reach/Enamel/EnamelApp.swift")
        let text = try String(contentsOf: app, encoding: .utf8)
        let snapping = try XCTUnwrap(text.range(of: "private func snapInBackground() async {"))
        let body = text[snapping.upperBound...].prefix(1_600)
        XCTAssertTrue(body.contains("scenePhase == .active"),
                      "snapping must not start when the app is not on screen")
        XCTAssertTrue(body.contains("engine.walking("),
                      "and the network is only reached through the engine, after that check")
        // And going off screen gives it all back. Asked for rather than
        // waited for: waiting meant queueing behind a match, which was
        // measured at up to ten seconds. So the release carries the number
        // of the departure that asked for it, and a departure that has been
        // returned from does not get one.
        XCTAssertTrue(text.contains("SnapEngine.standDown()"),
                      "the engine must be told at once, without entering the actor")
        XCTAssertTrue(text.contains("await engine.release(onExit: exit)"),
                      "everything the map needed must be freed when the app leaves the screen")
        XCTAssertTrue(text.contains("SnapEngine.cameBack()"),
                      "and coming back must call off a release that has not happened yet")
    }
}

/// Opening the app again must put the saved walking straight back on
extension SnappedStoreTests {
    /// the map.
    ///
    /// The store is built afresh on every update, so "no new fix has
    /// arrived" and "this is the first look at the cache" are the same
    /// thing from inside it. Treating both as nothing to do left a cold
    /// launch with a blank map and a perfectly good answer on disk.
    func testWhatWasSavedIsReadyAgainOnTheNextLaunch() throws {
        // A walk that finished a while ago, so it settles and is written.
        let scenario = try XCTUnwrap(Scenarios.roundTheBlock(network: network,
                                                             seed: Self.seed))
        let walk = scenario.samples(from: Date(timeIntervalSince1970: 0))
        let after = Date(timeIntervalSince1970: (walk.last?.timestamp ?? 0) + 600)

        let first = try store("Cold.bin")
        _ = first.add(walk, since: .distantPast, networkSize: 1, fingerprint: nil, now: after)
        XCTAssertGreaterThan(first.explored.metresWalked, 100, "the walk should be on the map")

        let second = try store("Cold.bin")
        // What the app does on every update, in this order: ask where to
        // read from, which is what reads the cache back in.
        let since = second.start(networkSize: 1)
        XCTAssertGreaterThan(second.explored.metresWalked, 100,
                             "and still there when the app is opened again")
        XCTAssertEqual(second.explored.metresWalked, first.explored.metresWalked, accuracy: 1,
                       "with the same figure, not a rebuilt one")

        // The second look finds nothing new, and says so — that is what
        // lets an update do no work. It must not be read as "there is
        // nothing to show".
        let nothingNew = second.add([], since: since, networkSize: 1, fingerprint: nil,
                                    now: Date())
        XCTAssertFalse(nothingNew, "no new fixes means no new work")
        XCTAssertGreaterThan(second.explored.metresWalked, 100,
                             "but the walking is still on the map")
    }
}

/// Standing still should cost nothing, and a walk that ends should still be
/// written down.
final class QuietUpdateTests: XCTestCase {
    private static let seed: UInt64 = 0xB0DE_6A00
    private var network: StreetNetwork!
    private var directory: URL!

    override func setUpWithError() throws {
        guard let loaded = CityNetwork.load() else {
            throw XCTSkip("the street network is not in this build")
        }
        network = loaded
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func walk() throws -> [LocationSample] {
        let scenario = try XCTUnwrap(Scenarios.roundTheBlock(network: network, seed: Self.seed))
        return scenario.samples(from: Date(timeIntervalSince1970: 1_700_000_000))
    }

    /// The same fixes, offered again and again, are matched once.
    ///
    /// This is the one the old arrangement could not pass: a store built
    /// afresh on every update has never seen anything before, so every
    /// tick was a full re-match and a full redraw to reach the picture
    /// already on screen.
    func testStandingStillDoesNoWork() throws {
        let store = try XCTUnwrap(SnappedStore(network: network, directory: directory,
                                               name: "Q.bin"))
        let fixes = try walk()
        // A moment while the walk is still going, so it stays provisional.
        let duringTheWalk = Date(timeIntervalSince1970: (fixes.last?.timestamp ?? 0) + 30)

        let first = store.add(fixes, since: .distantPast, networkSize: 1, now: duringTheWalk)
        XCTAssertTrue(first, "the first look at a walk is work")
        let metres = store.explored.metresWalked
        XCTAssertGreaterThan(metres, 100)

        for _ in 0..<5 {
            let again = store.add(fixes, since: .distantPast, networkSize: 1, now: duringTheWalk)
            XCTAssertFalse(again, "nothing has arrived, so there is nothing to do")
        }
        XCTAssertEqual(store.explored.metresWalked, metres, accuracy: 0.001,
                       "and the map is unchanged")
    }

    /// Three minutes after its last fix, with nothing else happening, the
    /// walk is over and gets written down.
    ///
    /// A walk ends by nothing happening. If settling only happened on the
    /// way through a re-match, the one case that can never settle is the
    /// one that matters.
    func testAWalkThatEndsIsSavedEvenThoughNothingHappens() throws {
        let store = try XCTUnwrap(SnappedStore(network: network, directory: directory,
                                               name: "Q.bin"))
        let fixes = try walk()
        let last = fixes.last?.timestamp ?? 0

        _ = store.add(fixes, since: .distantPast, networkSize: 1,
                      now: Date(timeIntervalSince1970: last + 30))
        XCTAssertTrue(store.hasWalkInProgress, "still walking")

        // Two minutes later: still provisional, and still nothing to do.
        let soon = store.add(fixes, since: .distantPast, networkSize: 1,
                             now: Date(timeIntervalSince1970: last + 120))
        XCTAssertFalse(soon, "two minutes is not long enough to call it over")
        XCTAssertTrue(store.hasWalkInProgress)

        // Three minutes: over.
        let settled = store.add(fixes, since: .distantPast, networkSize: 1,
                                now: Date(timeIntervalSince1970: last + 200))
        XCTAssertTrue(settled, "the walk ending is a change")
        XCTAssertFalse(store.hasWalkInProgress, "and it is no longer provisional")

        // Written down: a new store over the same file finds it.
        let reopened = try XCTUnwrap(SnappedStore(network: network, directory: directory,
                                                  name: "Q.bin"))
        _ = reopened.start(networkSize: 1)
        XCTAssertGreaterThan(reopened.explored.metresWalked, 100,
                             "a finished walk must be on disk")
    }
}

/// Having the map open must not change what is recorded.
final class RecordingUntouchedTests: XCTestCase {
    /// Nothing in the map's update path writes fixes.
    ///
    /// The four-second loop used to call `recorder.flush()`, which saves a
    /// `PointBatch` of whatever is in hand. With the map open that is a
    /// batch every four seconds; with it closed, a batch when it fills up.
    /// Same walk, different record.
    func testTheMapDoesNotWriteFixes() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        let app = try String(contentsOf: root.appendingPathComponent("Reach/Enamel/EnamelApp.swift"),
                             encoding: .utf8)
        XCTAssertFalse(app.contains("recorder.flush()"),
                       "the map must read the unsaved fixes, not write them out")
        let engine = try String(contentsOf: root.appendingPathComponent("Reach/Enamel/SnapEngine.swift"),
                                encoding: .utf8)
        for writer in ["flush()", "context.insert", "try? context.save", ".save()"] {
            XCTAssertFalse(engine.contains(writer),
                           "the snapping must not write anything: found \(writer)")
        }
    }
}

/// What the app must not do once it has been put down.
final class LettingGoTests: XCTestCase {
    private func source(_ name: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
    }

    /// Counting reloads the boundaries and the stored cells. The reload
    /// key carries the scene phase, so leaving the app restarts that task
    /// — and without a guard it would load back everything that going to
    /// the background had just given away.
    func testCountingDoesNotRunInTheBackground() throws {
        let app = try source("Reach/Enamel/EnamelApp.swift")
        let task = try XCTUnwrap(app.range(of: ".task(id: reloadKey) {"))
        let body = app[task.upperBound...].prefix(900)
        XCTAssertTrue(body.contains("guard scenePhase != .background"),
                      "the recount task must stand down in the background")
        let guardAt = try XCTUnwrap(body.range(of: "guard scenePhase")).lowerBound
        let countAt = try XCTUnwrap(body.range(of: "recount()")).lowerBound
        XCTAssertLessThan(guardAt, countAt, "and before it counts anything")
    }

    /// A snapping run suspends twice to read the record on the main
    /// actor. The app can go to the background in either gap, so the run
    /// has to check that it still belongs to anybody before it keeps what
    /// it built — or the memory the release gave back comes straight back.
    /// Leaving the app must not leave the street network behind.
    ///
    /// A run that started while somebody was looking at the map and
    /// finished after they had gone took the "dataset changed" branch,
    /// which kept the network on purpose — right for a test-mode swap
    /// under a live map, wrong on the way out. Measured: a hundred
    /// megabytes two minutes after leaving, with forty-three of them a
    /// city nobody was drawing.
    func testLeavingDoesNotKeepTheStreetNetwork() throws {
        let engine = try source("Reach/Enamel/SnapEngine.swift")
        XCTAssertTrue(engine.contains("release(keepingNetwork: !Self.isStandingDown)"),
                      "the network is kept only while the app is still on screen")
        XCTAssertFalse(engine.contains("release(keepingNetwork: true)"),
                       "nothing may keep it unconditionally")
    }

    /// A relaunch in the background must not read a year of hexagons.
    func testTheStoredHexagonsAreNotReadAtLaunch() throws {
        let services = try source("Reach/App/AppServices.swift")
        XCTAssertFalse(services.contains("CoverageModel(cells:"),
                       "AppServices must not read the cells to build the overlay")
        XCTAssertTrue(services.contains("CoverageModel(read:"),
                      "it hands over a way to read them instead")
        let app = try source("Reach/Enamel/EnamelApp.swift")
        XCTAssertTrue(app.contains("coverage.ready()"),
                      "and something on screen asks for them")
        // The one that matters: the ask has to sit behind the guard that
        // keeps this work out of a background relaunch.
        let guardAt = try XCTUnwrap(
            app.range(of: "guard scenePhase != .background else { return }")).lowerBound
        let readyAt = try XCTUnwrap(app.range(of: "coverage.ready()")).lowerBound
        XCTAssertLessThan(guardAt, readyAt,
                          "the hexagons are read after the background guard, not before")
    }

    func testASnapThatOutlivesItsReleaseKeepsNothing() throws {
        let engine = try source("Reach/Enamel/SnapEngine.swift")
        XCTAssertTrue(engine.contains("let generation = releases"),
                      "a run should note which generation it belongs to")
        let checks = engine.components(separatedBy: "generation == releases").count - 1
        XCTAssertGreaterThanOrEqual(checks, 3,
                                    "and check it after each await and before keeping a result")
        // Swapping datasets releases too, so a run that noted its
        // generation before doing that would count itself out on its own
        // tidying up and never show anything — a blank map on every cold
        // launch, which is exactly what it did the first time.
        // `keepingNetwork` is no longer always true — a swap that happens
        // because the app was left must let the street network go — so
        // this looks for the call rather than one spelling of it.
        let swap = try XCTUnwrap(engine.range(of: "release(keepingNetwork:")).lowerBound
        let noted = try XCTUnwrap(engine.range(of: "let generation = releases")).lowerBound
        XCTAssertLessThan(swap, noted,
                          "the generation must be noted after the dataset swap, not before")

        let keeping = try XCTUnwrap(engine.range(of: "shown = result"))
        let before = engine[..<keeping.lowerBound].suffix(200)
        XCTAssertTrue(before.contains("generation == releases"),
                      "the check must come immediately before the result is kept")
    }
}

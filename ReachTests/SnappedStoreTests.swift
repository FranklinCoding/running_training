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
        XCTAssertEqual(Set(callers), ["EnamelApp.swift", "TestModeController.swift"],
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
        XCTAssertTrue(body.contains("CityNetwork.load()"),
                      "and the network is read inside it, after that check")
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

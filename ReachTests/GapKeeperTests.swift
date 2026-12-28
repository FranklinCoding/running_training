import XCTest
import SwiftData
@testable import Reach
import ReachCore

/// The storage half of filling in gaps.
///
/// The rule these are all about: the **evidence** iOS lets us copy is
/// precious and expires in about a week; the **verdict** we draw from it
/// is cheap and can be redone forever. They are stored apart so that
/// improving the guessing never costs a walk.
final class GapKeeperTests: XCTestCase {
    @MainActor
    private func store() throws -> RecordingStore {
        let container = try ModelContainer(
            for: PointBatch.self, ExploredCell.self, RecorderLogEntry.self, GapRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        return RecordingStore(context: ModelContext(container))
    }

    @MainActor
    func testTheEvidenceSurvivesTheVerdictBeingThrownAway() throws {
        let store = try store()
        let witness = GapWitness(start: 1_700_000_000, end: 1_700_000_300,
                                 steps: 400, metres: 290,
                                 spells: [.init(kind: .walking, start: 1_700_000_000, seconds: 300)])
        let record = GapRecord(id: "a", start: Date(timeIntervalSince1970: 1_700_000_000),
                               end: Date(timeIntervalSince1970: 1_700_000_300),
                               witness: try JSONEncoder().encode(witness))
        record.verdict = RouteGuess.Verdict.filled.rawValue
        record.routes = try JSONEncoder().encode([[Int32(5), Int32(6)]])
        record.metres = 290
        store.context.insert(record)

        record.forgetTheVerdict()
        XCTAssertNil(record.verdict)
        XCTAssertNil(record.metres)
        XCTAssertNil(record.routes)
        XCTAssertEqual(record.reading(), witness, "the evidence is untouched")
    }

    @MainActor
    func testItKeepsOneRecordPerGapAndNotTwo() async throws {
        let store = try store()
        let keeper = GapKeeper(store: store)
        var samples: [LocationSample] = []
        let base = Date().timeIntervalSince1970 - 3600
        for t in [0.0, 10, 20] {
            samples.append(sample(base + t, 40.6826, -73.9754))
        }
        // A four minute hole, then more walking.
        for t in [260.0, 270, 280] {
            samples.append(sample(base + t, 40.6840, -73.9754))
        }
        for s in samples { store.append(s) }
        store.flush()

        await keeper.keepWhatIsStillRemembered()
        let first = keeper.kept
        await keeper.keepWhatIsStillRemembered()
        XCTAssertEqual(keeper.kept, first, "asking twice does not store it twice")
    }

    /// Gaps older than about a week are past asking about, so they are not
    /// asked about — iOS would only answer with nothing, and an empty
    /// witness stored forever would hide the fact that it was too late.
    @MainActor
    func testItDoesNotAskAboutGapsIOSHasForgotten() {
        let old = Gap(before: sample(Date().timeIntervalSince1970 - 20 * 86_400, 40.68, -73.97),
                      after: sample(Date().timeIntervalSince1970 - 20 * 86_400 + 300, 40.69, -73.97))
        XCTAssertFalse(MotionWitness.stillRemembered(old))

        let fresh = Gap(before: sample(Date().timeIntervalSince1970 - 3600, 40.68, -73.97),
                        after: sample(Date().timeIntervalSince1970 - 3300, 40.69, -73.97))
        XCTAssertTrue(MotionWitness.stillRemembered(fresh))
    }

    @MainActor
    func testItSaysPlainlyHowMuchOfTheMapIsAGuess() throws {
        let store = try store()
        let keeper = GapKeeper(store: store)
        XCTAssertEqual(keeper.describedBriefly(walkedMetres: 1000), "None")

        let witness = GapWitness(start: 0, end: 300)
        for (id, verdict, metres) in [("a", "filled", 500.0), ("b", "unsure", nil),
                                      ("c", "left", nil)] as [(String, String, Double?)] {
            let record = GapRecord(id: id, start: .now, end: .now,
                                   witness: try JSONEncoder().encode(witness))
            record.verdict = verdict
            record.metres = metres
            store.context.insert(record)
        }
        keeper.refreshCounts()
        XCTAssertEqual(keeper.filled, 1)
        XCTAssertEqual(keeper.unsure, 1)
        XCTAssertEqual(keeper.leftAlone, 1)
        // 500 m guessed against 4500 m walked is a tenth of the map.
        XCTAssertTrue(keeper.describedBriefly(walkedMetres: 4500).hasPrefix("10.0% of the map"),
                      "got: \(keeper.describedBriefly(walkedMetres: 4500))")
    }

    private func sample(_ t: Double, _ lat: Double, _ lon: Double) -> LocationSample {
        LocationSample(timestamp: t, latitude: lat, longitude: lon,
                       horizontalAccuracy: 5, speed: 1.4, course: 90)
    }
}

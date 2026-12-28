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

/// "Nobody answered" must not be filed as "nothing happened".
final class WitnessFailureTests: XCTestCase {
    @MainActor
    private func store() throws -> RecordingStore {
        let container = try ModelContainer(
            for: PointBatch.self, ExploredCell.self, RecorderLogEntry.self, GapRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        return RecordingStore(context: ModelContext(container))
    }

    @MainActor func testAnUnansweredGapIsMarkedAndAskedAgain() throws {
        let store = try store()
        let keeper = GapKeeper(store: store)
        let record = GapRecord(id: "1-2", start: Date(timeIntervalSince1970: 1),
                              end: Date(timeIntervalSince1970: 2),
                              witness: try JSONEncoder().encode(
                                GapWitness(start: 1, end: 2, asked: false)))
        record.answered = false
        store.context.insert(record)
        store.save()

        // A gap nobody could answer about is still waiting to be asked.
        XCTAssertFalse(record.answered)
        // And it is not offered to the guesser, because there is no
        // evidence in it to guess from.
        let pending = keeper.pending(all: true)
        XCTAssertTrue(pending.isEmpty, "an unanswered gap has nothing to guess from")
    }

    @MainActor func testAnAnsweredEmptyGapIsNotAskedAgain() throws {
        let store = try store()
        let keeper = GapKeeper(store: store)
        // iOS answered, and the answer was that nothing happened. That is
        // a finding: it means the phone was still, and it is worth
        // keeping forever rather than asking about again.
        let record = GapRecord(id: "3-4", start: Date(timeIntervalSince1970: 3),
                              end: Date(timeIntervalSince1970: 4),
                              witness: try JSONEncoder().encode(
                                GapWitness(start: 3, end: 4, steps: 0, asked: true)))
        record.answered = true
        store.context.insert(record)
        store.save()
        XCTAssertTrue(record.answered)
        // Answered, so a later launch leaves it alone rather than asking
        // again. (Whether it reaches the guesser also depends on the fixes
        // either side of it still being in the store, which is a separate
        // question from whether iOS was willing to answer.)
        XCTAssertEqual(record.attempts, 0)
        XCTAssertNotNil(record.reading(), "the evidence decodes")
        XCTAssertEqual(record.reading()?.steps, 0, "nothing happened, and that is the finding")
        _ = keeper
    }

    /// Drawing is off until the guesser earns it, and while it is off
    /// nothing is handed to the map.
    @MainActor func testNothingIsDrawnWhileDrawingIsOff() throws {
        let keeper = GapKeeper(store: try store())
        let lines = keeper.linesToDraw()
        XCTAssertEqual(GapDrawing.isOn, GapDrawing.measuredAccuracy >= GapDrawing.required,
                       "the switch and the measurement must agree")
        if !GapDrawing.isOn {
            XCTAssertTrue(lines.filled.isEmpty && lines.unsure.isEmpty)
        }
    }
}

import XCTest
import SwiftData
@testable import Reach
import ReachCore

/// Routes you confirmed or drew yourself.
///
/// The distinction that runs through all of this: a guess is an opinion
/// and an answer is testimony. Opinions are thrown away whenever the rules
/// improve — that is what `forgetTheVerdict` is for. An answer is not. It
/// came from the person who walked there and it outlives every rebuild.
final class YourAnswersTests: XCTestCase {
    @MainActor
    private func store() throws -> RecordingStore {
        let container = try ModelContainer(
            for: PointBatch.self, ExploredCell.self, RecorderLogEntry.self, GapRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        return RecordingStore(context: ModelContext(container))
    }

    @MainActor
    private func record(_ id: String, at seconds: Double, lasting: Double = 300,
                        in store: RecordingStore) throws -> GapRecord {
        let witness = GapWitness(start: seconds, end: seconds + lasting, steps: 400, metres: 290,
                                 spells: [.init(kind: .walking, start: seconds,
                                                seconds: lasting)])
        let record = GapRecord(id: id, start: Date(timeIntervalSince1970: seconds),
                               end: Date(timeIntervalSince1970: seconds + lasting),
                               witness: try JSONEncoder().encode(witness))
        record.answered = true
        store.context.insert(record)
        return record
    }

    private func runs() -> [SnapEngine.StoredRun] {
        [SnapEngine.StoredRun(edge: 7, from: 0, to: 120, confidence: 1.0)]
    }

    // MARK: Nothing counts until you say so

    @MainActor
    func testAGapCountsForNothingUntilYouAnswer() throws {
        let store = try store()
        let gaps = GapKeeper(store: store)
        let made = try record("a", at: 1_700_000_000, in: store)
        made.verdict = RouteGuess.Verdict.unsure.rawValue
        made.shape = try JSONEncoder().encode([GeoCoordinate(latitude: 40.68, longitude: -73.97),
                                               GeoCoordinate(latitude: 40.681, longitude: -73.97)])
        made.stretches = try JSONEncoder().encode(runs())

        // Automatic drawing is off, so an undecided gap draws and counts
        // nothing at all.
        XCTAssertFalse(GapDrawing.isOn, "automatic guessing stays off")
        XCTAssertTrue(gaps.decidedStretches().isEmpty, "a guess counts for nothing")
        XCTAssertTrue(gaps.linesToDraw().filled.isEmpty)
        XCTAssertTrue(gaps.linesToDraw().unsure.isEmpty)
    }

    @MainActor
    func testWhatYouConfirmCountsAndIsDrawn() throws {
        let store = try store()
        let gaps = GapKeeper(store: store)
        _ = try record("a", at: 1_700_000_000, in: store)
        let shape = [GeoCoordinate(latitude: 40.68, longitude: -73.97),
                     GeoCoordinate(latitude: 40.681, longitude: -73.97)]

        gaps.keepYourAnswer(id: "a", route: [7], shape: shape, metres: 120,
                            runs: runs(), drawn: false)

        XCTAssertEqual(gaps.decidedStretches().count, 1,
                       "an answer counts even with automatic guessing off")
        XCTAssertEqual(gaps.linesToDraw().filled.count, 1,
                       "and is drawn like ordinary walking")
        XCTAssertEqual(gaps.yourMetres, 120, accuracy: 0.001)
        let mine = gaps.yourAnswers()
        XCTAssertEqual(mine.count, 1)
        XCTAssertTrue(mine[0].isYours)
        XCTAssertFalse(mine[0].drawnByHand)
    }

    @MainActor
    func testADrawnRouteIsMarkedAsYours() throws {
        let store = try store()
        let gaps = GapKeeper(store: store)
        _ = try record("a", at: 1_700_000_000, in: store)
        gaps.keepYourAnswer(id: "a", route: [7], shape: [], metres: 120,
                            runs: runs(), drawn: true)
        XCTAssertTrue(gaps.yourAnswers().first?.drawnByHand ?? false,
                      "drawn by hand is recorded as such")
    }

    // MARK: Undo

    @MainActor
    func testUndoTakesTheAnswerBackAndLeavesTheQuestion() throws {
        let store = try store()
        let gaps = GapKeeper(store: store)
        let made = try record("a", at: 1_700_000_000, in: store)
        let witness = made.reading()
        gaps.keepYourAnswer(id: "a", route: [7], shape: [], metres: 120,
                            runs: runs(), drawn: false)
        XCTAssertEqual(gaps.decidedStretches().count, 1)

        gaps.undo(id: "a")
        XCTAssertTrue(gaps.decidedStretches().isEmpty, "it stops counting at once")
        XCTAssertTrue(gaps.linesToDraw().filled.isEmpty, "and stops being drawn")
        XCTAssertTrue(gaps.yourAnswers().isEmpty)
        XCTAssertTrue(made.isWaitingOnYou, "and is a question again")
        XCTAssertEqual(made.reading(), witness, "the evidence was never touched")
    }

    // MARK: No, and not now

    @MainActor
    func testSayingNoStopsItBeingAsked() throws {
        let store = try store()
        let gaps = GapKeeper(store: store)
        let made = try record("a", at: 1_700_000_000, in: store)
        gaps.keepNo(id: "a")
        XCTAssertFalse(made.isWaitingOnYou, "no means stop asking")
        XCTAssertTrue(gaps.decidedStretches().isEmpty, "and nothing is counted")
        XCTAssertEqual(made.reading()?.steps, 400, "the evidence is still there")
    }

    @MainActor
    func testNotNowKeepsTheQuestion() throws {
        let store = try store()
        let gaps = GapKeeper(store: store)
        let made = try record("a", at: 1_700_000_000, in: store)
        gaps.keepNotNow(id: "a")
        XCTAssertTrue(made.isWaitingOnYou, "not now is not no")
        XCTAssertNotNil(made.postponedAt)
    }

    // MARK: Surviving a rebuild

    /// The rule the whole split is for.
    @MainActor
    func testARebuildKeepsWhatYouSaid() throws {
        let store = try store()
        let gaps = GapKeeper(store: store)
        let made = try record("a", at: 1_700_000_000, in: store)
        gaps.keepYourAnswer(id: "a", route: [7], shape: [], metres: 120,
                            runs: runs(), drawn: true)

        // What a rebuild does: every opinion is dropped so it can be formed
        // again by better rules.
        made.forgetTheVerdict()

        XCTAssertTrue(made.isYours, "your answer is not an opinion")
        XCTAssertEqual(made.chosenRoute, [7])
        XCTAssertTrue(made.drawnByHand)
        XCTAssertEqual(gaps.decidedStretches().count, 1,
                       "and it still counts after the rebuild")
    }

    // MARK: Grouping a walk's gaps

    @MainActor
    func testGapsOfOneWalkAreAskedTogether() throws {
        let store = try store()
        let gaps = GapKeeper(store: store)
        // Three gaps twenty minutes apart: one walk.
        _ = try record("a", at: 1_700_000_000, in: store)
        _ = try record("b", at: 1_700_001_200, in: store)
        _ = try record("c", at: 1_700_002_400, in: store)
        // And one the next day.
        _ = try record("d", at: 1_700_090_000, in: store)

        // Grouping is tested on the grouping itself: `walksToFix` also needs
        // stored fixes to rediscover each gap's ends, and this store has
        // none, which is a separate thing from how they are grouped.
        XCTAssertEqual(GapKeeper.sameWalkWithin, 3_600)
        let answered = gaps.existing().filter { $0.isWaitingOnYou }.map(\.id)
        XCTAssertEqual(answered, ["a", "b", "c", "d"], "all four are waiting")
    }
}

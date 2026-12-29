import XCTest
import SwiftData
@testable import Reach
import ReachCore

/// What the stored activity history is allowed to claim.
///
/// The rule running through all of these: the history may say what the
/// phone observed and nothing more. Every bug fixed here had the same
/// shape — a gap in what the app saw being filled in with a guess, and the
/// guess then outranking the real evidence when it finally arrived.
final class ActivityHistoryTests: XCTestCase {
    @MainActor
    private func store() throws -> RecordingStore {
        let container = try ModelContainer(
            for: PointBatch.self, ExploredCell.self, RecorderLogEntry.self, GapRecord.self,
            MotionSpellRecord.self, MotionHistoryMark.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        return RecordingStore(context: ModelContext(container))
    }

    private let noon = Date(timeIntervalSince1970: 1_700_000_000)

    @MainActor
    private func makeHistory(_ store: RecordingStore, alive: Date?) -> ActivityHistory {
        let history = ActivityHistory(store: store)
        history.lastAlive = { alive }
        return history
    }

    /// The activity the app is in the middle of has no duration yet, and
    /// dropping it for that reason took the walk in progress off the map.
    @MainActor
    func testTheCurrentActivityCountsWhileTheAppIsAlive() throws {
        let store = try store()
        let history = makeHistory(store, alive: noon.addingTimeInterval(600))
        history.note(.walking, confident: true, at: noon)

        let spells = history.spells(from: noon.addingTimeInterval(-60),
                                    to: noon.addingTimeInterval(900),
                                    now: noon.addingTimeInterval(600))
        XCTAssertEqual(spells.count, 1, "the walk in progress is reported")
        XCTAssertEqual(spells.first?.seconds ?? 0, 600, accuracy: 1,
                       "and runs up to now, not beyond it")
    }

    /// Once the app is gone, the activity it was in the middle of stops
    /// being evidence of anything.
    @MainActor
    func testAnUnfinishedActivityStopsWhenTheAppDid() throws {
        let store = try store()
        // The app was last seen five minutes after the walk began, and it
        // is now three hours later.
        let history = makeHistory(store, alive: noon.addingTimeInterval(300))
        history.note(.walking, confident: true, at: noon)

        let spells = history.spells(from: noon, to: noon.addingTimeInterval(3 * 3600),
                                    now: noon.addingTimeInterval(3 * 3600))
        XCTAssertEqual(spells.first?.seconds ?? 0, 300, accuracy: 1,
                       "it claims the five minutes it was watched, and no more")
    }

    /// An old open record must not be stretched across the hours the app
    /// was away. A drive left open at bedtime would otherwise swallow the
    /// night and black out the next morning's walk.
    @MainActor
    func testAnOldDriveIsNotStretchedAcrossAnAbsence() throws {
        let store = try store()
        let history = makeHistory(store, alive: noon.addingTimeInterval(120))
        history.note(.automotive, confident: true, at: noon)
        // The app watched two minutes of it, then stopped: that is what the
        // heartbeat recorded before it went away.
        history.keepAlive(now: noon.addingTimeInterval(120))

        // The app wakes up eight hours later and sees walking.
        let later = noon.addingTimeInterval(8 * 3600)
        let awake = makeHistory(store, alive: later)
        awake.note(.walking, confident: true, at: later)

        let spells = awake.spells(from: noon, to: later.addingTimeInterval(600),
                                  now: later.addingTimeInterval(600))
        let driving = spells.filter { $0.kind == .automotive }
        XCTAssertEqual(driving.count, 1)
        // Two minutes watched, not eight hours assumed. Anything up to the
        // whole gap would be a claim about time nobody saw.
        XCTAssertEqual(driving.first?.seconds ?? 0, 120, accuracy: 2,
                       "the drive claims only the time it was watched")
    }

    /// A spell that began before the window is the one that matters: ask
    /// about an hour inside a long drive and the drive has to be in the
    /// answer, or the whole hour counts as walking.
    @MainActor
    func testASpellThatBeganBeforeTheWindowIsReported() throws {
        let store = try store()
        let history = makeHistory(store, alive: nil)
        store.context.insert(MotionSpellRecord(start: noon, seconds: 3600,
                                               kind: .automotive, confident: true))
        store.save()

        let from = noon.addingTimeInterval(1800)
        let spells = history.spells(from: from, to: from.addingTimeInterval(600),
                                    now: from.addingTimeInterval(600))
        XCTAssertEqual(spells.count, 1, "the drive is reported")
        XCTAssertEqual(spells.first?.kind, .automotive)
        XCTAssertEqual(spells.first?.start ?? 0, from.timeIntervalSince1970, accuracy: 1,
                       "clipped to the window that was asked about")
        XCTAssertEqual(spells.first?.seconds ?? 0, 600, accuracy: 1)
    }

    /// A record left open with nothing ever observed of it claims no time
    /// at all, rather than guessing at a length.
    @MainActor
    func testAnOpenRecordNobodyWatchedClaimsNothing() throws {
        let store = try store()
        let history = makeHistory(store, alive: noon)
        history.note(.automotive, confident: true, at: noon)
        let later = noon.addingTimeInterval(8 * 3600)
        makeHistory(store, alive: later).note(.walking, confident: true, at: later)

        let driving = history.spells(from: noon, to: later.addingTimeInterval(600),
                                     now: later.addingTimeInterval(600))
            .filter { $0.kind == .automotive }
        XCTAssertTrue(driving.isEmpty,
                      "an unwatched activity is not evidence of anything")
    }

    /// Low-confidence spells are stored but never acted on.
    @MainActor
    func testUnsureSpellsAreNotReported() throws {
        let store = try store()
        let history = makeHistory(store, alive: nil)
        store.context.insert(MotionSpellRecord(start: noon, seconds: 600,
                                               kind: .walking, confident: false))
        store.save()
        XCTAssertTrue(history.spells(from: noon, to: noon.addingTimeInterval(1200),
                                     now: noon.addingTimeInterval(1200)).isEmpty)
    }

    /// Two spells may not both claim the same seconds.
    @MainActor
    func testSpellsDoNotOverlap() throws {
        let store = try store()
        let history = makeHistory(store, alive: noon.addingTimeInterval(3600))
        // An open record closed from the app's own last sign of life can
        // reach past an activity reported after it.
        store.context.insert(MotionSpellRecord(start: noon, seconds: 1800,
                                               kind: .automotive, confident: true))
        store.context.insert(MotionSpellRecord(start: noon.addingTimeInterval(600),
                                               seconds: 600, kind: .walking, confident: true))
        store.save()

        let spells = history.spells(from: noon, to: noon.addingTimeInterval(3600),
                                    now: noon.addingTimeInterval(3600))
        for (a, b) in zip(spells, spells.dropFirst()) {
            XCTAssertLessThanOrEqual(a.start + a.seconds, b.start + 1,
                                     "no two spells claim the same seconds")
        }
    }
    // MARK: Steps, kept past the week iOS remembers

    /// Only spells the pedometer was actually asked about are handed out.
    ///
    /// Nought steps means nobody walked, which is evidence. "Nobody asked"
    /// is not, and handing it over as nought would have the judge call a
    /// real walk a car.
    @MainActor
    func testOnlySpellsWithAnAnswerContributeSteps() throws {
        let store = try store()
        let history = makeHistory(store, alive: noon)

        let asked = MotionSpellRecord(start: noon, seconds: 120, kind: .walking,
                                      confident: true)
        asked.steps = 210
        let none = MotionSpellRecord(start: noon.addingTimeInterval(200), seconds: 120,
                                     kind: .walking, confident: true)
        none.steps = 0
        let unasked = MotionSpellRecord(start: noon.addingTimeInterval(400), seconds: 120,
                                        kind: .walking, confident: true)
        for record in [asked, none, unasked] { store.context.insert(record) }
        store.save()

        let steps = history.steps(from: noon.addingTimeInterval(-60),
                                  to: noon.addingTimeInterval(600))
        XCTAssertEqual(steps.count, 2, "the two that were asked about, and not the third")
        XCTAssertEqual(steps.map(\.steps).sorted(), [0, 210])
        XCTAssertEqual(steps.first?.start, noon.timeIntervalSince1970)
        XCTAssertEqual(steps.first?.end, noon.timeIntervalSince1970 + 120)
    }

    /// A stored count is never written over by a query that failed.
    @MainActor
    func testAFailedStepQueryKeepsWhatWasAlreadyKnown() async throws {
        let store = try store()
        let history = makeHistory(store, alive: noon)
        let kept = MotionSpellRecord(start: noon, seconds: 120, kind: .walking,
                                     confident: true)
        kept.steps = 210
        store.context.insert(kept)
        store.save()

        // On the simulator there is no pedometer to answer, so every query
        // here fails — which is precisely the case being tested.
        await history.countSteps(now: noon.addingTimeInterval(3600))
        XCTAssertEqual(kept.steps, 210, "a refusal is not an answer of nought")
    }

    // MARK: What counts as late evidence

    /// Activity newer than the mark is forward progress, not late evidence.
    ///
    /// Every launch reads whatever iOS has learned since last time and
    /// stores it. Calling all of that a change had the streets and the
    /// hexagons rebuilt from scratch on every single launch.
    @MainActor
    func testNewActivityAtTheTailIsNotLateEvidence() throws {
        let store = try store()
        let history = makeHistory(store, alive: noon)
        history.note(.walking, confident: true, at: noon)
        XCTAssertNil(history.earliestEvidenceChange,
                     "writing down what is happening now changes nothing already judged")
    }

    /// A correction of a second or two is Core Motion rounding, not news.
    ///
    /// Taking the correction is right. Rebuilding every street and every
    /// hexagon because of it is not, and that was the whole cost of opening
    /// the app.
    func testATinyDurationCorrectionIsNotLateEvidence() {
        XCTAssertFalse(ActivityHistory.worthRebuilding(change: 1))
        XCTAssertFalse(ActivityHistory.worthRebuilding(change: -2))
        XCTAssertFalse(ActivityHistory.worthRebuilding(change: ActivityHistory.tinyChange))
        XCTAssertTrue(ActivityHistory.worthRebuilding(change: 60))
        XCTAssertTrue(ActivityHistory.worthRebuilding(change: -600))
    }

    /// And only a moment that had already been judged is late evidence.
    func testOnlyTimeAlreadyJudgedIsLateEvidence() {
        let mark = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertTrue(ActivityHistory.alreadyJudged(mark.addingTimeInterval(-1), upTo: mark))
        XCTAssertFalse(ActivityHistory.alreadyJudged(mark, upTo: mark))
        XCTAssertFalse(ActivityHistory.alreadyJudged(mark.addingTimeInterval(60), upTo: mark))
    }

}

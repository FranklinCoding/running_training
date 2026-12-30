import XCTest
@testable import Reach

/// Leaving the app and coming straight back.
///
/// Giving the map back no longer waits for the snapping engine, because
/// waiting for it meant queueing behind a match that cannot be interrupted
/// — ten seconds, measured, on an ordinary build. The release is asked for
/// instead and happens when the engine can take it.
///
/// Which opens the door this closes. Ten seconds is long enough to leave,
/// come back, and have the map drawn again, and a release that arrives then
/// would tear down the map of somebody who is looking at it. So a release
/// belongs to the departure that asked for it, and a departure that has
/// been returned from no longer gets one.
final class LeavingAndComingBackTests: XCTestCase {
    override func setUp() {
        super.setUp()
        SnapEngine.cameBack()
    }

    func testADepartureAsksForItsOwnRelease() {
        let exit = SnapEngine.standDown()
        XCTAssertTrue(SnapEngine.isStandingDown, "the engine is told at once")
        XCTAssertTrue(SnapEngine.stillAway(onExit: exit),
                      "and the release this departure asked for still stands")
    }

    func testComingBackCancelsTheRelease() {
        let exit = SnapEngine.standDown()
        SnapEngine.cameBack()
        XCTAssertFalse(SnapEngine.isStandingDown)
        XCTAssertFalse(SnapEngine.stillAway(onExit: exit),
                       "a release asked for before coming back must not happen")
    }

    /// Leaving, returning, and leaving again, all inside the time one match
    /// takes. Only the newest departure may be acted on.
    func testOnlyTheNewestDepartureCounts() {
        let first = SnapEngine.standDown()
        SnapEngine.cameBack()
        let second = SnapEngine.standDown()
        XCTAssertNotEqual(first, second, "each departure is its own")
        XCTAssertFalse(SnapEngine.stillAway(onExit: first),
                       "the first departure's release is stale")
        XCTAssertTrue(SnapEngine.stillAway(onExit: second))
    }

    /// Leaving and returning over and over, as fast as somebody can do it.
    func testLeavingAndReturningManyTimes() {
        var exits: [Int] = []
        for _ in 0..<50 {
            exits.append(SnapEngine.standDown())
            SnapEngine.cameBack()
        }
        XCTAssertEqual(Set(exits).count, 50, "no two departures share a number")
        for exit in exits {
            XCTAssertFalse(SnapEngine.stillAway(onExit: exit),
                           "every one of them was returned from")
        }
        let last = SnapEngine.standDown()
        XCTAssertTrue(SnapEngine.stillAway(onExit: last),
                      "and the one nobody came back from still stands")
    }

    /// A run already queued when somebody leaves must not clear the flag by
    /// starting. Only coming back clears it.
    func testAQueuedRunDoesNotCancelTheStandDown() async {
        let engine = SnapEngine()
        let exit = SnapEngine.standDown()
        let letGo = await engine.release(onExit: exit)
        XCTAssertTrue(letGo, "the release happens when nobody has come back")
        XCTAssertTrue(SnapEngine.isStandingDown,
                      "and releasing does not itself mean they are back")
    }

    func testALateReleaseIsIgnoredAfterComingBack() async {
        let engine = SnapEngine()
        let exit = SnapEngine.standDown()
        SnapEngine.cameBack()
        let letGo = await engine.release(onExit: exit)
        XCTAssertFalse(letGo, "the map stays up for somebody who is looking at it")
    }
}

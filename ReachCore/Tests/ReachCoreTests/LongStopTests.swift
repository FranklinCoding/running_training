import XCTest
@testable import ReachCore

/// A short walk inside a long stop. GPS is off, the phone is sitting
/// somewhere for hours, and somewhere in the middle of it somebody walks
/// a few blocks and comes back.
final class LongStopTests: XCTestCase {
    private func fix(_ time: Double, _ latitude: Double, _ longitude: Double)
        -> LocationSample {
        LocationSample(timestamp: time, latitude: latitude, longitude: longitude,
                       horizontalAccuracy: 9, speed: -1, course: -1)
    }

    private func spell(_ kind: MotionKind, at start: Double, for seconds: Double)
        -> GapWitness.Spell {
        GapWitness.Spell(kind: kind, start: start, seconds: seconds)
    }

    /// Three hours of silence with eleven minutes of walking in it. By
    /// length alone the gap is hopeless; by the phone's own history the
    /// eleven minutes are worth looking at.
    func testAShortWalkInsideALongStopIsFound() {
        let samples = [fix(0, 40.6815, -73.9771), fix(10_800, 40.6829, -73.9762)]
        let spells = [
            spell(.stationary, at: 0, for: 4_000),
            spell(.walking, at: 4_000, for: 660),
            spell(.stationary, at: 4_660, for: 6_140),
        ]
        XCTAssertTrue(GapFinder.gaps(in: samples).isEmpty,
                      "by length alone it is thrown away")
        let found = GapFinder.gaps(in: samples, spells: spells)
        XCTAssertEqual(found.count, 1, "with the history it is found")
        XCTAssertEqual(found.first?.seconds ?? 0, 10_800, accuracy: 1)
    }

    /// With no history for a long gap, it stays rejected. There is then
    /// genuinely no way to know what happened in it.
    func testALongGapWithNoHistoryStaysRejected() {
        let samples = [fix(0, 40.6815, -73.9771), fix(10_800, 40.6829, -73.9762)]
        XCTAssertTrue(GapFinder.gaps(in: samples, spells: []).isEmpty)
    }

    /// A ride inside the gap is never guessed at, however much walking
    /// there was as well.
    func testARideInsideTheGapIsLeftAlone() {
        let samples = [fix(0, 40.6815, -73.9771), fix(10_800, 40.7589, -73.9851)]
        let spells = [
            spell(.stationary, at: 0, for: 3_000),
            spell(.walking, at: 3_000, for: 400),
            spell(.automotive, at: 3_400, for: 1_500),
            spell(.stationary, at: 4_900, for: 5_900),
        ]
        XCTAssertTrue(GapFinder.gaps(in: samples, spells: spells).isEmpty,
                      "a drive in the gap means the ends are not joined")
    }

    /// Hours of walking inside a gap is not a gap in a walk any more.
    func testTooMuchWalkingIsStillRejected() {
        let samples = [fix(0, 40.6815, -73.9771), fix(14_000, 40.7589, -73.9851)]
        let spells = [spell(.walking, at: 100, for: 13_000)]
        XCTAssertTrue(GapFinder.gaps(in: samples, spells: spells).isEmpty)
    }

    /// Sitting still for hours, with no walking in it, is not a gap worth
    /// filling — nothing was missed.
    func testSittingStillIsNotAGapWorthFilling() {
        let samples = [fix(0, 40.6815, -73.9771), fix(10_800, 40.6815, -73.9771)]
        let spells = [spell(.stationary, at: 0, for: 10_800)]
        XCTAssertTrue(GapFinder.gaps(in: samples, spells: spells).isEmpty,
                      "nothing happened, so nothing is missing")
    }

    /// Ordinary short gaps are unaffected by any of this.
    func testShortGapsWorkAsBefore() {
        let samples = [fix(0, 40.6815, -73.9771), fix(600, 40.6829, -73.9762)]
        XCTAssertEqual(GapFinder.gaps(in: samples).count, 1)
        XCTAssertEqual(GapFinder.gaps(in: samples, spells: []).count, 1,
                       "a ten-minute gap needs no excuse")
    }
}

/// Resting ninety minutes rather than thirty, and the geofence that has to
/// catch a two-block walk.
final class RestBeforeSleepingTests: XCTestCase {
    func testTheDefaultRestIsNinetyMinutes() {
        XCTAssertEqual(TrackingPolicy.Configuration().sleepDuration, 5_400)
    }

    func testTheGeofenceIsAHundredMetres() {
        XCTAssertEqual(TrackingPolicy.Configuration().geofenceRadius, 100)
    }

    /// An hour still no longer switches GPS off, which is the whole point.
    func testAnHourStillKeepsTheUpdatesRunning() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(LocationSample(
            timestamp: 0, latitude: 40.6815, longitude: -73.9771,
            horizontalAccuracy: 8, speed: 0, course: -1)))
        _ = policy.handle(.motion(.stationary, confident: true, at: 10))
        _ = policy.handle(.tick(at: 200))
        XCTAssertTrue(policy.mode.isResting, "three minutes still is resting")

        _ = policy.handle(.tick(at: 3_700))
        XCTAssertTrue(policy.mode.isResting,
                      "an hour still is still resting, so a walk is not missed")

        _ = policy.handle(.tick(at: 5_600))
        XCTAssertTrue(policy.mode.isStationary, "ninety minutes still does switch it off")
    }

    /// And the three settings can be compared on real walks.
    func testTheRestCanBeChangedForATrial() {
        var policy = TrackingPolicy()
        policy.useRestBeforeSleeping(1_800)
        XCTAssertEqual(policy.configuration.sleepDuration, 1_800)
        policy.useRestBeforeSleeping(10_800)
        XCTAssertEqual(policy.configuration.sleepDuration, 10_800)
    }
}

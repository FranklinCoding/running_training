import XCTest
import CoreLocation
@testable import Reach
import ReachCore

/// Guards on the CoreLocation settings that keep recording alive with the
/// screen off.
///
/// These read the source rather than run it, and that limitation is the
/// point: the simulator always delivers location to a foreground process,
/// so it cannot tell a setting that keeps a real phone awake from one that
/// lets it be suspended. A test here cannot prove the fix works. What it
/// can do is stop the three settings being quietly changed back, which is
/// how the walk was lost in the first place.
final class BackgroundRecordingTests: XCTestCase {
    private func source(_ name: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
    }

    private func recorder() throws -> String { try source("Reach/Recording/LocationRecorder.swift") }

    /// A distance filter means Core Location has nothing to deliver until
    /// you have moved, and an app with nothing to deliver can be suspended.
    func testUpdatesAreAskedForWithNoDistanceFilter() throws {
        let text = try recorder()
        XCTAssertTrue(text.contains("manager.distanceFilter = kCLDistanceFilterNone"),
                      "the updates must not be filtered by distance")
        XCTAssertFalse(text.contains("manager.distanceFilter = 5"),
                       "the five metre filter is what the thinner replaced")
        XCTAssertFalse(text.contains("manager.distanceFilter = 20"),
                       "the twenty metre filter is what the thinner replaced")
    }

    /// Hiding the indicator is reported to cost the background from iOS
    /// 16.4 on, and showing it is what the person is owed anyway.
    func testTheBackgroundIndicatorIsShownWhileRecording() throws {
        let text = try recorder()
        XCTAssertTrue(text.contains("manager.showsBackgroundLocationIndicator = true"))
        let hidden = text.components(separatedBy: "manager.showsBackgroundLocationIndicator = false")
        // Only where updates have just been stopped.
        XCTAssertEqual(hidden.count - 1, 2, "the indicator is only hidden when updates stop")
    }

    /// Apple's documented way to say background location use is deliberate.
    /// It has to come back when iOS relaunches the app, which it does by
    /// hanging off the same action that starts the updates.
    func testABackgroundSessionIsHeldForAsLongAsUpdatesRun() throws {
        let text = try recorder()
        XCTAssertTrue(text.contains("CLBackgroundActivitySession()"))
        let begin = try XCTUnwrap(text.range(of: "private func beginUpdates")).lowerBound
        let session = try XCTUnwrap(text.range(of: "beginSession()", range: begin..<text.endIndex))
        let start = try XCTUnwrap(text.range(of: "manager.startUpdatingLocation()", range: begin..<text.endIndex))
        XCTAssertLessThan(session.lowerBound, start.lowerBound,
                          "the session must exist before updates start")
        XCTAssertTrue(text.contains("session?.invalidate()"), "and be given back when they stop")

        // But not across a restart: dropping it there would leave an
        // instant holding no session, at the moment we are least safe.
        let restart = try XCTUnwrap(text.range(of: "case .restartContinuousUpdates(let profile):"))
        let arm = text[restart.upperBound...].prefix(600)
        XCTAssertFalse(arm.contains("session?.invalidate()"),
                       "the session is kept across a restart")
    }

    /// Every fix reaches the policy; only some are written down. If these
    /// were the other way round the policy would see a filtered view of
    /// the walk and read the quiet as standing still all over again.
    func testEveryFixReachesThePolicyAndOnlySomeAreStored() throws {
        let text = try recorder()
        let record = try XCTUnwrap(text.range(of: "private func record(")).lowerBound
        let thin = try XCTUnwrap(text.range(of: "thinner.keep(", range: record..<text.endIndex))
        let append = try XCTUnwrap(text.range(of: "store.append(sample)", range: record..<text.endIndex))
        XCTAssertLessThan(thin.lowerBound, append.lowerBound, "thin before saving")

        // In receive(), the policy is told about the fix whatever record() did.
        let receive = try XCTUnwrap(text.range(of: "private func receive(")).lowerBound
        // To the end of the switch over the mode, rather than a fixed
        // number of characters: a comment added inside it is not a change
        // in behaviour and should not fail this.
        let after = text[receive...]
        let body = after.range(of: "reportTallyIfDue()").map { after[..<$0.lowerBound] } ?? after
        XCTAssertTrue(body.contains("record(sample)"))
        XCTAssertTrue(body.contains("handle(.location(sample))"),
                      "the policy must see the fix even when it is not stored")
    }

    /// The recording lamp has to be able to say something other than
    /// RECORDING, or a stalled walk looks exactly like a good one.
    func testTheMapCanSayRecordingIsGettingNothing() throws {
        let map = try source("Reach/Enamel/EnamelMapScreen.swift")
        XCTAssertTrue(map.contains("NO SIGNAL"))
        XCTAssertTrue(map.contains("health == .stalled"))
        // Not the support yellow: that means new ground and nothing else.
        XCTAssertTrue(map.contains("palette.stopped"))
        XCTAssertFalse(map.contains("isStalled { return palette.support"))
    }

    /// The stored format is untouched: fixes still go in as LocationSample
    /// through the same call.
    func testNothingAboutTheStoredFormatChanged() throws {
        let text = try recorder()
        XCTAssertTrue(text.contains("store.append(sample)"))
        XCTAssertTrue(text.contains("coverage.add(store.record(touches))"))
    }
}

/// The accuracies, where ReachCore's enum meets CoreLocation's constants.
final class AccuracyTests: XCTestCase {
    func testTheMetreFiguresReachTheRightConstants() {
        XCTAssertEqual(LocationAccuracy.best.coreLocationValue, kCLLocationAccuracyBest)
        XCTAssertEqual(LocationAccuracy.metres(10).coreLocationValue,
                       kCLLocationAccuracyNearestTenMeters)
        XCTAssertEqual(LocationAccuracy.metres(100).coreLocationValue,
                       kCLLocationAccuracyHundredMeters)
        XCTAssertEqual(LocationAccuracy.metres(3000).coreLocationValue,
                       kCLLocationAccuracyThreeKilometers)
    }

    /// Resting has to stay alive, and the iOS 16.4 reports advise 100 m or
    /// better for that. Three kilometres is a test option, never a default.
    func testRestingDefaultsToAHundredMetres() {
        let configuration = TrackingPolicy.Configuration()
        XCTAssertEqual(configuration.restingAccuracy, .metres(100))
        XCTAssertEqual(configuration.restingAccuracy.coreLocationValue,
                       kCLLocationAccuracyHundredMeters)
        XCTAssertNotEqual(configuration.restingAccuracy.coreLocationValue,
                          kCLLocationAccuracyThreeKilometers)
    }

    /// The gap clock has to start when moving starts, or an hour parked
    /// reads as an hour-long gap in a walk and buries the real ones.
    func testTheGapClockRestartsWithEachWalk() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent(
            "Reach/Recording/LocationRecorder.swift"), encoding: .utf8)
        let moving = try XCTUnwrap(text.range(of: "case .moving:\n            // The gap clock starts here"))
        let reset = try XCTUnwrap(text.range(of: "lastFixArrived = nil", range: moving.lowerBound..<text.endIndex))
        XCTAssertLessThan(reset.lowerBound,
                          try XCTUnwrap(text.range(of: "case .resting:", range: moving.lowerBound..<text.endIndex)).lowerBound,
                          "the clock is cleared on entering moving")
    }
}

/// The policy's half of stall recovery, run rather than read.
final class StallRecoveryTests: XCTestCase {
    private let barclays = GeoCoordinate(latitude: 40.6826, longitude: -73.9754)

    private func sample(_ t: Double, _ at: GeoCoordinate) -> LocationSample {
        LocationSample(timestamp: t, latitude: at.latitude, longitude: at.longitude,
                       horizontalAccuracy: 5, speed: 1.4, course: 90)
    }

    /// The whole failure, end to end: a walk that goes quiet, is kicked
    /// back into life, and finishes properly.
    func testAWalkSurvivesTheFixesStopping() throws {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(sample(0, barclays)))

        // Six minutes of nothing — the length of the gap in the real log —
        // with Core Motion reporting a walk throughout.
        for t in stride(from: 10.0, through: 370, by: 10) {
            _ = policy.handle(.motion(.walking, confident: true, at: t))
            for action in policy.handle(.tick(at: t)) {
                XCTAssertNotEqual(action, .stopContinuousUpdates,
                                  "GPS was switched off \\(t)s into the walk")
            }
        }
        XCTAssertEqual(policy.mode, .moving, "still recording after the gap the real walk lost")
        XCTAssertTrue(policy.isStalled)

        // The fixes come back and the walk carries on.
        var east = 0.0
        for t in stride(from: 380.0, through: 500, by: 1) {
            east += 1.4
            _ = policy.handle(.location(sample(t, GeoCoordinate(
                latitude: barclays.latitude,
                longitude: barclays.longitude + east / (111_320 * cos(barclays.latitude * .pi / 180))))))
        }
        XCTAssertFalse(policy.isStalled, "recovered")
        XCTAssertEqual(policy.mode, .moving)
    }
}

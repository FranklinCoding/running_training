import XCTest
@testable import ReachCore

final class TrackingPolicyTests: XCTestCase {
    func testStartsMovingAndClearsStaleGeofence() {
        var policy = TrackingPolicy()
        XCTAssertEqual(policy.handle(.start(at: 0)), [.clearGeofence, .startContinuousUpdates(.onFoot)])
        XCTAssertEqual(policy.mode, .moving)
        XCTAssertEqual(policy.handle(.start(at: 1)), [], "starting twice does nothing")
    }

    func testGoesStationaryAfterThreeMinutesInOnePlace() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        for t in stride(from: 0.0, through: 175, by: 5) {
            XCTAssertEqual(policy.handle(.location(sample(t, offset(barclays, north: t.truncatingRemainder(dividingBy: 10))))), [])
        }
        let actions = policy.handle(.location(sample(180, barclays)))
        XCTAssertEqual(actions, [.stopContinuousUpdates, .breakTrace, .setGeofence(center: barclays, radius: 150)])
        XCTAssertEqual(policy.mode, .stationary(anchor: barclays))
    }

    func testTickNoticesDwellEvenAfterTheFixesStop() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(sample(10, barclays)))
        // Silence now gets a nudge first — with no distance filter the
        // phone should be sending a fix a second — but the dwell still
        // wins once it has run its three minutes.
        XCTAssertEqual(policy.handle(.tick(at: 120)), [.restartContinuousUpdates(.onFoot)])
        XCTAssertEqual(policy.handle(.tick(at: 190)).first, .stopContinuousUpdates)
    }

    func testWalkingKeepsGPSOn() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        for t in stride(from: 0.0, through: 600, by: 1) {
            XCTAssertEqual(policy.handle(.location(sample(t, offset(barclays, east: t * 1.4)))), [])
        }
        XCTAssertEqual(policy.mode, .moving)
    }

    func testMotionVetoesStationaryInTraffic() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(sample(0, barclays)))
        _ = policy.handle(.motion(.automotive, confident: true, at: 170))
        XCTAssertEqual(policy.handle(.tick(at: 200)), [.restartContinuousUpdates(.vehicle)],
                       "in a car 30 s ago and nothing arriving: ask again, don't switch GPS off")
        XCTAssertNotEqual(policy.mode, .stationary(anchor: barclays))
        XCTAssertEqual(policy.handle(.tick(at: 235)).first, .stopContinuousUpdates)
    }

    func testMotionSwitchesProfile() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        XCTAssertEqual(policy.handle(.motion(.automotive, confident: true, at: 5)), [.startContinuousUpdates(.vehicle)])
        XCTAssertEqual(policy.handle(.motion(.automotive, confident: true, at: 6)), [])
        XCTAssertEqual(policy.handle(.motion(.walking, confident: false, at: 7)), [], "low confidence is ignored")
        XCTAssertEqual(policy.handle(.motion(.walking, confident: true, at: 8)), [.startContinuousUpdates(.onFoot)])
        XCTAssertEqual(policy.handle(.motion(.stationary, confident: true, at: 9)), [])
    }

    func testWakesFromStationary() {
        func stationaryPolicy() -> TrackingPolicy {
            var policy = TrackingPolicy()
            _ = policy.handle(.start(at: 0))
            _ = policy.handle(.location(sample(0, barclays)))
            _ = policy.handle(.tick(at: 200))
            return policy
        }
        let wake: [TrackingAction] = [.clearGeofence, .startContinuousUpdates(.onFoot)]

        var a = stationaryPolicy()
        XCTAssertEqual(a.handle(.geofenceExit(at: 500)), wake)
        XCTAssertEqual(a.mode, .moving)

        var b = stationaryPolicy()
        XCTAssertEqual(b.handle(.visitDeparture(at: 500)), wake)

        var c = stationaryPolicy()
        XCTAssertEqual(c.handle(.significantChange(sample(500, offset(barclays, north: 100)))), [], "too close to be real")
        XCTAssertEqual(c.handle(.significantChange(sample(600, offset(barclays, north: 900)))), wake)

        var d = stationaryPolicy()
        XCTAssertEqual(d.handle(.motion(.stationary, confident: true, at: 500)), [])
        XCTAssertEqual(d.handle(.motion(.cycling, confident: true, at: 510)), wake)
    }

    func testGivesUpWhenNoFixEverArrives() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        // It asks again on the way, but with nothing from Core Motion to
        // say anybody is moving it still gives up at six minutes rather
        // than hunt for a satellite indoors until the battery is flat.
        XCTAssertEqual(policy.handle(.tick(at: 300)), [.restartContinuousUpdates(.onFoot)])
        XCTAssertEqual(policy.handle(.tick(at: 360)), [.stopContinuousUpdates, .breakTrace])
        XCTAssertEqual(policy.mode, .stationary(anchor: nil))
        // With no anchor, any significant change wakes us.
        XCTAssertEqual(policy.handle(.significantChange(sample(400, barclays))).last, .startContinuousUpdates(.onFoot))
    }

    func testStopTurnsEverythingOff() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        XCTAssertEqual(policy.handle(.stop), [.stopContinuousUpdates, .clearGeofence, .breakTrace])
        XCTAssertEqual(policy.mode, .off)
        XCTAssertEqual(policy.handle(.geofenceExit(at: 10)), [])
    }

    /// Replays the walk–dwell–walk GPX: exactly one stop, about three minutes
    /// after standing still, then GPS comes back when the geofence is left.
    func testWalkDwellWalkFixture() throws {
        let samples = try Fixture.samples("WalkDwellWalk")
        let t0 = try XCTUnwrap(samples.first).timestamp
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: t0))
        var stops: [Double] = []
        var anchor: GeoCoordinate?
        for s in samples {
            if case .stationary(let a) = policy.mode, let a {
                // Simulate CLMonitor: report leaving the geofence.
                if Geo.distance(a, s.coordinate) > 150 { _ = policy.handle(.geofenceExit(at: s.timestamp)) }
                continue
            }
            let actions = policy.handle(.location(s))
            if actions.contains(.stopContinuousUpdates) {
                stops.append(s.timestamp - t0)
                if case .stationary(let a) = policy.mode { anchor = a }
            }
        }
        XCTAssertEqual(stops.count, 1)
        // Walking ends ~600 s in; the stop should come ~180 s later.
        XCTAssertEqual(try XCTUnwrap(stops.first), 780, accuracy: 15)
        let atlanticAveEast = GeoCoordinate(latitude: 40.6811, longitude: -73.9655)
        XCTAssertLessThan(Geo.distance(try XCTUnwrap(anchor), atlanticAveEast), 30)
        XCTAssertEqual(policy.mode, .moving, "walked away, so GPS is back on")
    }
}


/// The bug this file was reopened for: on a real walk the fixes stopped
/// arriving and the policy read the silence as standing still, so it
/// switched GPS off six minutes in and lost the rest of the walk.
final class StallTests: XCTestCase {
    /// The log that started it: "GPS on" at 4:48, "GPS off, waiting to
    /// leave" at 4:54, and several blocks missing from the track.
    func testWalkingWithNoFixesNeverSwitchesGPSOff() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(sample(0, barclays)))

        var restarts = 0
        // Twenty minutes of Core Motion saying "walking" and Core Location
        // saying nothing at all — the real failure, drawn out.
        for t in stride(from: 30.0, through: 1200, by: 30) {
            _ = policy.handle(.motion(.walking, confident: true, at: t))
            for action in policy.handle(.tick(at: t)) {
                if case .restartContinuousUpdates = action { restarts += 1 }
                XCTAssertNotEqual(action, .stopContinuousUpdates,
                                  "switched GPS off at \(t)s while Core Motion said walking")
            }
        }
        XCTAssertEqual(policy.mode, .moving)
        XCTAssertTrue(policy.isStalled, "twenty minutes of silence is a stall")
        XCTAssertGreaterThanOrEqual(restarts, 10, "it should keep asking, not wait quietly")
    }

    /// And it must not nag: one kick per stallTimeout, not one per tick.
    func testItAsksAgainAtAMeasuredPace() {
        var policy = TrackingPolicy()
        let gap = policy.configuration.stallTimeout
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(sample(0, barclays)))

        var kicks: [Double] = []
        for t in stride(from: 1.0, through: 300, by: 1) {
            _ = policy.handle(.motion(.walking, confident: true, at: t))
            if policy.handle(.tick(at: t)).contains(.restartContinuousUpdates(.onFoot)) {
                kicks.append(t)
            }
        }
        XCTAssertFalse(kicks.isEmpty)
        XCTAssertEqual(try XCTUnwrap(kicks.first), gap, accuracy: 1.5,
                       "the first kick comes one stallTimeout into the silence")
        for (earlier, later) in zip(kicks, kicks.dropFirst()) {
            XCTAssertGreaterThanOrEqual(later - earlier, gap - 0.001)
        }
    }

    /// A fix arriving clears the stall, and the ordinary dwell still ends
    /// the walk afterwards.
    func testOneFixEndsTheStallAndTheWalkStillFinishes() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(sample(0, barclays)))
        _ = policy.handle(.tick(at: 100))
        XCTAssertTrue(policy.isStalled)

        _ = policy.handle(.location(sample(101, offset(barclays, east: 60))))
        XCTAssertFalse(policy.isStalled, "a fix arrived")
        XCTAssertEqual(policy.restarts, 0, "the count starts again")

        // Standing at the new spot: the dwell ends the walk as it always did.
        XCTAssertEqual(policy.handle(.tick(at: 290)).first, .stopContinuousUpdates)
        XCTAssertEqual(policy.mode, .stationary(anchor: offset(barclays, east: 60)))
    }

    /// Standing still with the fixes still arriving must not look like a
    /// stall — this is the ordinary end of every walk.
    func testStandingStillWithFixesArrivingIsNotAStall() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        var stopped = false
        for t in stride(from: 0.0, through: 200, by: 1) {
            for action in policy.handle(.location(sample(t, barclays))) {
                if action == .stopContinuousUpdates { stopped = true }
                if case .restartContinuousUpdates = action {
                    XCTFail("asked again at \(t)s while fixes were arriving")
                }
            }
        }
        XCTAssertTrue(stopped, "three minutes in one place still ends the walk")
        XCTAssertFalse(policy.isStalled)
    }
}

final class FixThinnerTests: XCTestCase {
    func testKeepsTheFirstFixAndThenEveryFiveMetres() {
        var thinner = FixThinner()
        XCTAssertTrue(thinner.keep(sample(0, barclays), profile: .onFoot), "the first one always")
        XCTAssertFalse(thinner.keep(sample(1, offset(barclays, east: 2)), profile: .onFoot))
        XCTAssertFalse(thinner.keep(sample(2, offset(barclays, east: 4.5)), profile: .onFoot))
        XCTAssertTrue(thinner.keep(sample(3, offset(barclays, east: 5.5)), profile: .onFoot))
        // Measured from the last one kept, not from the start.
        XCTAssertFalse(thinner.keep(sample(4, offset(barclays, east: 8)), profile: .onFoot))
        XCTAssertTrue(thinner.keep(sample(5, offset(barclays, east: 11)), profile: .onFoot))
    }

    func testAVehicleIsThinnedHarder() {
        var thinner = FixThinner()
        XCTAssertTrue(thinner.keep(sample(0, barclays), profile: .vehicle))
        XCTAssertFalse(thinner.keep(sample(1, offset(barclays, east: 12)), profile: .vehicle))
        XCTAssertTrue(thinner.keep(sample(2, offset(barclays, east: 25)), profile: .vehicle))
    }

    /// Standing still writes nothing down, which is the point — but a very
    /// slow shuffle should still be a line rather than two distant points.
    func testStandingStillStoresNothingButASlowWalkStillLands() {
        var thinner = FixThinner()
        XCTAssertTrue(thinner.keep(sample(0, barclays), profile: .onFoot))
        for t in stride(from: 1.0, through: 55, by: 1) {
            XCTAssertFalse(thinner.keep(sample(t, offset(barclays, east: 0.3)), profile: .onFoot),
                           "nothing moved at \(t)s")
        }
        XCTAssertTrue(thinner.keep(sample(61, offset(barclays, east: 0.3)), profile: .onFoot),
                      "a minute deserves a point even if the phone has not moved")
    }

    func testBreakingTheTraceKeepsTheNextFix() {
        var thinner = FixThinner()
        XCTAssertTrue(thinner.keep(sample(0, barclays), profile: .onFoot))
        XCTAssertFalse(thinner.keep(sample(1, offset(barclays, east: 1)), profile: .onFoot))
        thinner.reset()
        XCTAssertTrue(thinner.keep(sample(2, offset(barclays, east: 1)), profile: .onFoot),
                      "a new line starts with a point")
    }

    /// The thinning must match what the distance filter used to do, or the
    /// stored record of a walk changes shape.
    func testAWalkIsStoredAtTheSameDensityAsBefore() {
        var thinner = FixThinner()
        var kept = 0
        // Ten minutes at 1.4 m/s with a fix a second, as the phone now sends.
        for t in stride(from: 0.0, through: 600, by: 1) where
            thinner.keep(sample(t, offset(barclays, east: t * 1.4)), profile: .onFoot) {
            kept += 1
        }
        // 840 m walked. A fix a second at 1.4 m/s only crosses the five
        // metre line every fourth one, so the points land about 5.6 m
        // apart and there are about 150 of them — which is what the phone
        // itself did with a five metre distance filter, for the same
        // reason: it was choosing from the same once-a-second fixes.
        XCTAssertEqual(Double(kept), 151, accuracy: 3)
        let spacing = 840.0 / Double(kept)
        XCTAssertGreaterThanOrEqual(spacing, 5)
        XCTAssertLessThan(spacing, 7)
    }
}

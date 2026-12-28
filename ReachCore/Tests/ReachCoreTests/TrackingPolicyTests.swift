import XCTest
@testable import ReachCore

/// Pulls the mode apart without caring which anchor it carries.
extension TrackingMode {
    var isMoving: Bool { if case .moving = self { return true }; return false }
    var isResting: Bool { if case .resting = self { return true }; return false }
    var isStationary: Bool { if case .stationary = self { return true }; return false }
}

final class TrackingPolicyTests: XCTestCase {
    func testStartsMovingAndClearsStaleGeofence() {
        var policy = TrackingPolicy()
        XCTAssertEqual(policy.handle(.start(at: 0)), [.clearGeofence, .startContinuousUpdates(.onFoot)])
        XCTAssertEqual(policy.mode, .moving)
        XCTAssertEqual(policy.accuracy, .best)
        XCTAssertEqual(policy.handle(.start(at: 1)), [], "starting twice does nothing")
    }

    /// Three minutes in one place no longer switches GPS off. It drops the
    /// accuracy and keeps the updates running, which is the change this
    /// whole state exists for: coming back is now a property change rather
    /// than starting location updates from the background.
    func testThreeMinutesInOnePlaceRestsRatherThanStops() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        for t in stride(from: 0.0, through: 175, by: 5) {
            let wobble = t.truncatingRemainder(dividingBy: 10)
            XCTAssertEqual(policy.handle(.location(sample(t, offset(barclays, north: wobble)))), [])
        }
        let actions = policy.handle(.location(sample(180, barclays)))
        XCTAssertEqual(actions, [.setAccuracy(.metres(100)), .breakTrace])
        XCTAssertTrue(policy.mode.isResting)
        XCTAssertEqual(policy.accuracy, .metres(100), "100 m, not 3 km: it has to stay alive")
    }

    /// And half an hour of that, with Core Motion agreeing, does switch it off.
    func testHalfAnHourStillSwitchesGPSOff() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(sample(0, barclays)))
        _ = policy.handle(.tick(at: 200))
        XCTAssertTrue(policy.mode.isResting)

        // Core Motion is sure nothing has moved, so no round trip is needed.
        _ = policy.handle(.motion(.stationary, confident: true, at: 300))
        let actions = policy.handle(.tick(at: 1900))
        XCTAssertEqual(actions, [.stopContinuousUpdates, .breakTrace,
                                 .setGeofence(center: barclays, radius: 150)])
        XCTAssertTrue(policy.mode.isStationary)
    }

    /// With Core Motion unsure, switching GPS off needs its history checked
    /// first. Silence is never enough on its own.
    func testSwitchingOffAsksCoreMotionFirst() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(sample(0, barclays)))
        _ = policy.handle(.tick(at: 200))
        XCTAssertEqual(policy.handle(.tick(at: 1900)), [.confirmStillness])
        XCTAssertTrue(policy.mode.isResting, "still resting until the answer comes")
        XCTAssertEqual(policy.handle(.tick(at: 1950)), [], "it does not ask twice")

        // The history says somebody walked: that was never stillness.
        XCTAssertEqual(policy.handle(.stillnessChecked(moved: true, at: 1960)), [.setAccuracy(.best)])
        XCTAssertTrue(policy.mode.isMoving)
    }

    func testTheHistorySayingNothingMovedSwitchesGPSOff() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(sample(0, barclays)))
        _ = policy.handle(.tick(at: 200))
        _ = policy.handle(.tick(at: 1900))
        XCTAssertEqual(policy.handle(.stillnessChecked(moved: false, at: 1960)).first, .stopContinuousUpdates)
        XCTAssertTrue(policy.mode.isStationary)
    }

    func testWalkingKeepsFullAccuracy() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        for t in stride(from: 0.0, through: 600, by: 1) {
            XCTAssertEqual(policy.handle(.location(sample(t, offset(barclays, east: t * 1.4)))), [])
        }
        XCTAssertEqual(policy.mode, .moving)
        XCTAssertEqual(policy.accuracy, .best)
    }

    func testMotionSwitchesProfile() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        XCTAssertEqual(policy.handle(.motion(.automotive, confident: true, at: 5)),
                       [.setAccuracy(.metres(10)), .startContinuousUpdates(.vehicle)])
        XCTAssertEqual(policy.handle(.motion(.automotive, confident: true, at: 6)), [])
        XCTAssertEqual(policy.handle(.motion(.walking, confident: false, at: 7)), [], "low confidence is ignored")
        XCTAssertEqual(policy.handle(.motion(.walking, confident: true, at: 8)),
                       [.setAccuracy(.best), .startContinuousUpdates(.onFoot)])
        XCTAssertEqual(policy.handle(.motion(.stationary, confident: true, at: 9)), [])
    }

    func testWakesFromStationary() {
        func sleeping() -> TrackingPolicy {
            var policy = TrackingPolicy()
            _ = policy.handle(.start(at: 0))
            _ = policy.handle(.location(sample(0, barclays)))
            _ = policy.handle(.tick(at: 200))
            _ = policy.handle(.motion(.stationary, confident: true, at: 300))
            _ = policy.handle(.tick(at: 1900))
            XCTAssertTrue(policy.mode.isStationary)
            return policy
        }
        let wake: [TrackingAction] = [.clearGeofence, .startContinuousUpdates(.onFoot)]

        var a = sleeping()
        XCTAssertEqual(a.handle(.geofenceExit(at: 2500)), wake)
        XCTAssertEqual(a.mode, .moving)

        var b = sleeping()
        XCTAssertEqual(b.handle(.visitDeparture(at: 2500)), wake)

        var c = sleeping()
        XCTAssertEqual(c.handle(.significantChange(sample(2500, offset(barclays, north: 100)))), [],
                       "too close to be real")
        XCTAssertEqual(c.handle(.significantChange(sample(2600, offset(barclays, north: 900)))), wake)

        var d = sleeping()
        XCTAssertEqual(d.handle(.motion(.stationary, confident: true, at: 2500)), [])
        XCTAssertEqual(d.handle(.motion(.cycling, confident: true, at: 2510)), wake)
    }

    /// Without Core Motion there is nothing to ask, so the old timeout has
    /// to stand or the phone would hunt for a satellite all night.
    func testWithoutCoreMotionItFallsBackToTheTimeout() {
        var configuration = TrackingPolicy.Configuration()
        configuration.motionAvailable = false
        var policy = TrackingPolicy(configuration: configuration)
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.tick(at: 200))
        XCTAssertTrue(policy.mode.isResting)
        XCTAssertEqual(policy.handle(.tick(at: 1900)).first, .stopContinuousUpdates)
        XCTAssertTrue(policy.mode.isStationary)
    }

    func testStopTurnsEverythingOff() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        XCTAssertEqual(policy.handle(.stop), [.stopContinuousUpdates, .clearGeofence, .breakTrace])
        XCTAssertEqual(policy.mode, .off)
        XCTAssertEqual(policy.handle(.geofenceExit(at: 10)), [])
    }

    /// Replays the walk–dwell–walk GPX: it rests about three minutes after
    /// standing still, and goes back to full accuracy on walking away.
    func testWalkDwellWalkFixture() throws {
        let samples = try Fixture.samples("WalkDwellWalk")
        let t0 = try XCTUnwrap(samples.first).timestamp
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: t0))
        var rests: [Double] = []
        var anchor: GeoCoordinate?
        for s in samples {
            let actions = policy.handle(.location(s))
            if actions.contains(.setAccuracy(.metres(100))) {
                rests.append(s.timestamp - t0)
                if case .resting(let a) = policy.mode { anchor = a }
            }
        }
        XCTAssertEqual(rests.count, 1)
        // Walking ends ~600 s in; the rest should come ~180 s later.
        XCTAssertEqual(try XCTUnwrap(rests.first), 780, accuracy: 20)
        let atlanticAveEast = GeoCoordinate(latitude: 40.6811, longitude: -73.9655)
        XCTAssertLessThan(Geo.distance(try XCTUnwrap(anchor), atlanticAveEast), 40)
        XCTAssertEqual(policy.mode, .moving, "walked away, so full accuracy is back")
        XCTAssertEqual(policy.accuracy, .best)
    }
}

/// The bug this file was reopened for: on a real walk the fixes stopped
/// arriving and the policy read the silence as standing still, so it
/// switched GPS off six minutes in and lost the rest of the walk.
final class StallTests: XCTestCase {
    /// The log that started it: "GPS on" at 4:48, "GPS off" at 4:54.
    func testWalkingWithNoFixesNeverSwitchesGPSOff() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(sample(0, barclays)))

        for t in stride(from: 30.0, through: 1200, by: 30) {
            _ = policy.handle(.motion(.walking, confident: true, at: t))
            for action in policy.handle(.tick(at: t)) {
                XCTAssertNotEqual(action, .stopContinuousUpdates,
                                  "switched GPS off at \(t)s while Core Motion said walking")
            }
        }
        XCTAssertEqual(policy.mode, .moving)
        XCTAssertEqual(policy.accuracy, .best, "a walk is never recorded at 100 m")
        XCTAssertTrue(policy.isStalled)
    }

    /// Core Motion reports changes, not a heartbeat. One "walking" event
    /// has to keep counting until a different one arrives — this is the
    /// exact shape of a real walk, and the old code lost it after 60 s.
    func testOneWalkingEventCarriesTheWholeWalk() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        // One event. Nothing from Core Motion ever again.
        _ = policy.handle(.motion(.walking, confident: true, at: 0))

        // Two minutes of fixes...
        for t in stride(from: 0.0, through: 120, by: 2) {
            _ = policy.handle(.location(sample(t, offset(barclays, east: t * 1.4))))
        }
        // ...then ten minutes of complete silence.
        for t in stride(from: 150.0, through: 720, by: 30) {
            for action in policy.handle(.tick(at: t)) {
                XCTAssertNotEqual(action, .stopContinuousUpdates, "GPS off at \(t)s")
                XCTAssertNotEqual(action, .setAccuracy(.metres(100)), "accuracy dropped at \(t)s")
            }
        }
        XCTAssertEqual(policy.mode, .moving, "one walking event still means walking")
        XCTAssertEqual(policy.activity, .walking)
        XCTAssertTrue(policy.motionSaysMoving)
    }

    /// And the latch releases the moment Core Motion says something else.
    func testADifferentActivityReplacesTheLatchedOne() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(sample(0, barclays)))
        _ = policy.handle(.motion(.walking, confident: true, at: 0))
        XCTAssertTrue(policy.motionSaysMoving)

        _ = policy.handle(.motion(.stationary, confident: true, at: 300))
        XCTAssertFalse(policy.motionSaysMoving)
        XCTAssertEqual(policy.activity, .stationary)
        _ = policy.handle(.tick(at: 400))
        XCTAssertTrue(policy.mode.isResting, "it can rest once Core Motion agrees")
    }

    /// A forty minute tunnel must not cost fifty restarts.
    func testItBacksOffOnTheSubwayAndRecoversAtStreetLevel() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(sample(0, barclays)))
        _ = policy.handle(.motion(.automotive, confident: true, at: 0))

        var kicks: [Double] = []
        for t in stride(from: 10.0, through: 2400, by: 10) {
            if policy.handle(.tick(at: t)).contains(where: {
                if case .restartContinuousUpdates = $0 { return true }
                return false
            }) { kicks.append(t) }
        }
        XCTAssertGreaterThan(kicks.count, 3, "it keeps trying")
        XCTAssertLessThan(kicks.count, 12, "forty minutes of tunnel, not fifty restarts")
        // Each wait is longer than the last, up to the cap.
        let waits = zip(kicks, kicks.dropFirst()).map { $1 - $0 }
        for (earlier, later) in zip(waits, waits.dropFirst()) {
            XCTAssertGreaterThanOrEqual(later, earlier, "the backoff never shortens")
        }
        XCTAssertLessThanOrEqual(try XCTUnwrap(waits.last), policy.configuration.maxStallInterval)

        // Out of the tunnel: one fix and it is recording at once. Still on
        // the vehicle profile, because Core Motion last said automotive —
        // ten metres, which is full power for a train, not the hundred
        // metres of resting.
        _ = policy.handle(.location(sample(2410, offset(barclays, east: 500))))
        XCTAssertEqual(policy.mode, .moving)
        XCTAssertEqual(policy.accuracy, .metres(10))
        // And stepping off onto the pavement puts it back to best.
        _ = policy.handle(.motion(.walking, confident: true, at: 2420))
        XCTAssertEqual(policy.accuracy, .best)
        XCTAssertFalse(policy.isStalled)
        XCTAssertEqual(policy.restarts, 0)
    }

    /// Resting because of silence, then a fix: straight back to full
    /// accuracy, without waiting for a timer.
    func testAFixWhileRestingComesBackToFullAccuracy() {
        var configuration = TrackingPolicy.Configuration()
        configuration.motionAvailable = false
        var policy = TrackingPolicy(configuration: configuration)
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.tick(at: 200))
        XCTAssertTrue(policy.mode.isResting)

        let actions = policy.handle(.location(sample(210, offset(barclays, east: 300))))
        XCTAssertTrue(actions.contains(.setAccuracy(.best)))
        XCTAssertTrue(actions.contains(.breakTrace), "a new line after the gap")
        XCTAssertEqual(policy.mode, .moving)
    }

    /// Standing still with fixes arriving must not look like a stall.
    func testStandingStillWithFixesArrivingIsNotAStall() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        var rested = false
        for t in stride(from: 0.0, through: 200, by: 1) {
            for action in policy.handle(.location(sample(t, barclays))) {
                if action == .setAccuracy(.metres(100)) { rested = true }
                if case .restartContinuousUpdates = action {
                    XCTFail("asked again at \(t)s while fixes were arriving")
                }
            }
        }
        XCTAssertTrue(rested, "three minutes in one place still ends the walk")
        XCTAssertFalse(policy.isStalled)
    }

    /// The headline rule, stated once on its own.
    func testSilenceAloneNeverSwitchesGPSOff() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(sample(0, barclays)))
        // An hour of nothing. Core Motion never says anything either way.
        for t in stride(from: 10.0, through: 3600, by: 10) {
            for action in policy.handle(.tick(at: t)) {
                XCTAssertNotEqual(action, .stopContinuousUpdates,
                                  "silence alone switched GPS off at \(t)s")
            }
        }
        XCTAssertFalse(policy.mode.isStationary)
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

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

    /// And ninety minutes of that, with Core Motion agreeing, does switch
    /// it off. Thirty was long enough to cover a coffee and nothing more:
    /// an evening in one place put GPS off well before the walk home.
    func testNinetyMinutesStillSwitchesGPSOff() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(sample(0, barclays)))
        _ = policy.handle(.tick(at: 200))
        XCTAssertTrue(policy.mode.isResting)

        // Core Motion is sure nothing has moved, so no round trip is needed.
        _ = policy.handle(.motion(.stationary, confident: true, at: 300))
        let actions = policy.handle(.tick(at: 5600))
        XCTAssertEqual(actions, [.stopContinuousUpdates, .breakTrace,
                                 .setGeofence(center: barclays, radius: 100)])
        XCTAssertTrue(policy.mode.isStationary)
    }

    /// With Core Motion unsure, switching GPS off needs its history checked
    /// first. Silence is never enough on its own.
    func testSwitchingOffAsksCoreMotionFirst() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(sample(0, barclays)))
        _ = policy.handle(.tick(at: 200))
        XCTAssertEqual(policy.handle(.tick(at: 5600)), [.confirmStillness])
        XCTAssertTrue(policy.mode.isResting, "still resting until the answer comes")
        XCTAssertEqual(policy.handle(.tick(at: 5650)), [], "it does not ask twice")

        // The history says somebody walked: that was never stillness.
        XCTAssertEqual(policy.handle(.stillnessChecked(moved: true, at: 5660)), [.setAccuracy(.best)])
        XCTAssertTrue(policy.mode.isMoving)
    }

    func testTheHistorySayingNothingMovedSwitchesGPSOff() {
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(sample(0, barclays)))
        _ = policy.handle(.tick(at: 200))
        _ = policy.handle(.tick(at: 5600))
        XCTAssertEqual(policy.handle(.stillnessChecked(moved: false, at: 5660)).first, .stopContinuousUpdates)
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
            _ = policy.handle(.tick(at: 5600))
            XCTAssertTrue(policy.mode.isStationary)
            return policy
        }
        let wake: [TrackingAction] = [.clearGeofence, .startContinuousUpdates(.onFoot)]

        var a = sleeping()
        XCTAssertEqual(a.handle(.geofenceExit(at: 5700)), wake)
        XCTAssertEqual(a.mode, .moving)

        var b = sleeping()
        XCTAssertEqual(b.handle(.visitDeparture(at: 5700)), wake)

        var c = sleeping()
        XCTAssertEqual(c.handle(.significantChange(sample(5700, offset(barclays, north: 100)))), [],
                       "too close to be real")
        XCTAssertEqual(c.handle(.significantChange(sample(5800, offset(barclays, north: 900)))), wake)

        var d = sleeping()
        XCTAssertEqual(d.handle(.motion(.stationary, confident: true, at: 5700)), [])
        XCTAssertEqual(d.handle(.motion(.cycling, confident: true, at: 5710)), wake)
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
        XCTAssertEqual(policy.handle(.tick(at: 5600)).first, .stopContinuousUpdates)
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
        // Somebody walking away from a rest: the trace breaks, and what was
        // held during the rest may be used to join the two halves. Going to
        // sleep or starting a drive breaks it outright instead.
        XCTAssertTrue(actions.contains(.joinAcrossRest), "a new line after the gap")
        XCTAssertEqual(policy.mode, .moving)
    }

    /// Only a resumed walk may join across a rest. Sleep, a drive and
    /// switching off break the trace outright: in none of them is there a
    /// second half of a walk to join to, so the fixes held during the rest
    /// belong to nothing.
    func testOnlyAResumedWalkJoinsAcrossARest() {
        // Going to sleep.
        var policy = TrackingPolicy()
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(sample(0, barclays)))
        _ = policy.handle(.tick(at: 200))
        _ = policy.handle(.motion(.stationary, confident: true, at: 300))
        let sleeping = policy.handle(.tick(at: 5600))
        XCTAssertTrue(sleeping.contains(.breakTrace), "sleep breaks the trace")
        XCTAssertFalse(sleeping.contains(.joinAcrossRest), "and joins nothing")

        // A drive beginning while resting.
        var driving = TrackingPolicy()
        _ = driving.handle(.start(at: 0))
        _ = driving.handle(.location(sample(0, barclays)))
        _ = driving.handle(.tick(at: 200))
        XCTAssertTrue(driving.mode.isResting)
        let drive = driving.handle(.motion(.automotive, confident: true, at: 250))
        XCTAssertTrue(drive.contains(.breakTrace), "a drive breaks the trace")
        XCTAssertFalse(drive.contains(.joinAcrossRest),
                       "the rest before a drive is not half of a walk")

        // A walk beginning while resting.
        var walking = TrackingPolicy()
        _ = walking.handle(.start(at: 0))
        _ = walking.handle(.location(sample(0, barclays)))
        _ = walking.handle(.tick(at: 200))
        let walk = walking.handle(.motion(.walking, confident: true, at: 250))
        XCTAssertTrue(walk.contains(.joinAcrossRest), "a walk may be joined up")
        XCTAssertFalse(walk.contains(.breakTrace))

        // Switching recording off.
        var stopping = TrackingPolicy()
        _ = stopping.handle(.start(at: 0))
        _ = stopping.handle(.location(sample(0, barclays)))
        _ = stopping.handle(.tick(at: 200))
        let off = stopping.handle(.stop)
        XCTAssertTrue(off.contains(.breakTrace))
        XCTAssertFalse(off.contains(.joinAcrossRest))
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

/// Leaving has to be shown, not suggested. While resting the fixes are
/// only good to a hundred metres, and a phone indoors reports positions
/// that wander by more than the dwell radius all night.
final class LeavingWhileRestingTests: XCTestCase {
    private func resting(at anchor: GeoCoordinate) -> TrackingPolicy {
        var policy = TrackingPolicy()
        var now = 1_000.0
        _ = policy.handle(.start(at: now))
        // Walk, then stand still long enough to rest.
        _ = policy.handle(.motion(.walking, confident: true, at: now))
        _ = policy.handle(.location(sample(at: anchor, time: now, accuracy: 8)))
        _ = policy.handle(.motion(.stationary, confident: true, at: now + 10))
        _ = policy.handle(.location(sample(at: anchor, time: now + 10, accuracy: 8)))
        now += 200
        _ = policy.handle(.tick(at: now))
        XCTAssertTrue(policy.mode.isResting, "three minutes still is resting")
        return policy
    }

    /// A point so many metres away on the given bearing.
    private func away(from origin: GeoCoordinate, metres: Double,
                      bearing degrees: Double) -> GeoCoordinate {
        let radians = degrees * .pi / 180
        let north = metres * cos(radians) / StreetNetwork.metresPerDegree
        let east = metres * sin(radians)
            / (StreetNetwork.metresPerDegree * cos(origin.latitude * .pi / 180))
        return GeoCoordinate(latitude: origin.latitude + north,
                             longitude: origin.longitude + east)
    }

    private func sample(at point: GeoCoordinate, time: Double,
                        accuracy: Double) -> LocationSample {
        LocationSample(timestamp: time, latitude: point.latitude,
                       longitude: point.longitude,
                       horizontalAccuracy: accuracy, speed: 0, course: -1)
    }

    /// Eight hours on a bedside table, with the position jumping about as
    /// it does indoors. Not one of those jumps may switch full GPS on.
    func testANightOfNoisyIndoorFixesNeverWakesGPS() {
        let anchor = GeoCoordinate(latitude: 40.6800, longitude: -73.9700)
        var policy = resting(at: anchor)
        var random = SplitMix64(seed: 0x1A7E)
        var time = 1_200.0
        var woke = 0

        // One fix a minute for eight hours.
        for _ in 0..<480 {
            time += 60
            // A jump of up to 90 m, reported with the honest 100 m error
            // that a coarse fix carries.
            let metres = random.nextDouble(in: 20...90)
            let bearing = random.nextDouble(in: 0...360)
            let wandered = away(from: anchor, metres: metres, bearing: bearing)
            _ = policy.handle(.tick(at: time))
            _ = policy.handle(.location(sample(at: wandered, time: time, accuracy: 100)))
            if policy.mode.isMoving { woke += 1 }
        }
        XCTAssertEqual(woke, 0, "indoor noise is not a departure")
        XCTAssertTrue(policy.mode.isResting || policy.mode.isStationary,
                      "after a night it should be resting or asleep, never walking")
    }

    /// Actually leaving, with good fixes, must be noticed quickly.
    func testARealDepartureIsNoticed() {
        let anchor = GeoCoordinate(latitude: 40.6800, longitude: -73.9700)
        var policy = resting(at: anchor)
        var time = 1_300.0
        // Walking away down the street, with ordinary outdoor accuracy.
        for step in 1...6 {
            time += 20
            let away = away(from: anchor, metres: Double(step) * 40, bearing: 90)
            _ = policy.handle(.location(sample(at: away, time: time, accuracy: 10)))
            if policy.mode.isMoving { break }
        }
        XCTAssertTrue(policy.mode.isMoving, "walking away from the anchor is leaving")
        XCTAssertLessThanOrEqual(time, 1_400.0, "and it should be noticed within a minute or so")
    }

    /// Core Motion saying you are walking is enough on its own; it does
    /// not have to wait for three agreeing fixes.
    func testCoreMotionAloneIsEnoughToLeave() {
        let anchor = GeoCoordinate(latitude: 40.6800, longitude: -73.9700)
        var policy = resting(at: anchor)
        _ = policy.handle(.motion(.walking, confident: true, at: 1_300))
        _ = policy.handle(.tick(at: 1_301))
        XCTAssertTrue(policy.mode.isMoving, "Core Motion saying walking is movement")
    }

    /// One good fix a long way off is still not enough on its own.
    func testOneDistantFixIsNotEnough() {
        let anchor = GeoCoordinate(latitude: 40.6800, longitude: -73.9700)
        var policy = resting(at: anchor)
        let away = away(from: anchor, metres: 300, bearing: 45)
        _ = policy.handle(.location(sample(at: away, time: 1_300, accuracy: 10)))
        XCTAssertTrue(policy.mode.isResting, "one fix is a rumour, not a departure")
    }
}

/// Core Motion's availability is a fact about the phone, not a default.
final class MotionAvailabilityTests: XCTestCase {
    func testWithoutCoreMotionItDoesNotWaitForAnAnswer() {
        var configuration = TrackingPolicy.Configuration()
        configuration.motionAvailable = false
        var policy = TrackingPolicy(configuration: configuration)
        _ = policy.handle(.start(at: 0))
        _ = policy.handle(.location(LocationSample(timestamp: 0, latitude: 40.68, longitude: -73.97,
                                           horizontalAccuracy: 8, speed: 1.3, course: -1)))
        // Long enough to rest and then to sleep.
        _ = policy.handle(.tick(at: 200))
        let actions = policy.handle(.tick(at: 5_600))
        XCTAssertFalse(actions.contains { if case .confirmStillness = $0 { return true }
                                          return false },
                       "there is nobody to ask, so it must not ask")
        XCTAssertTrue(policy.mode.isStationary, "it falls back to the timeout instead")
    }

    func testAvailabilityCanChangeWhileRunning() {
        var policy = TrackingPolicy()
        XCTAssertTrue(policy.configuration.motionAvailable)
        policy.motionBecame(available: false)
        XCTAssertFalse(policy.configuration.motionAvailable)
        policy.motionBecame(available: true)
        XCTAssertTrue(policy.configuration.motionAvailable)
    }
}

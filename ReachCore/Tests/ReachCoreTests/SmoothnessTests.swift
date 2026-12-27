import XCTest
@testable import ReachCore

/// Whether the thing stays smooth: a live walk, a year of history, and the
/// work a pan asks for.
///
/// These are timings, so they carry generous limits — a machine under load
/// is slower than one that is not, and a test that fails because something
/// else was compiling is a test people learn to ignore. They are here to
/// catch the order of magnitude: a tenth of a second is fine, ten seconds
/// is a frozen app.
final class SmoothnessTests: XCTestCase {
    private var network: StreetNetwork!

    override func setUpWithError() throws {
        network = try BundledNetwork.required()
    }

    /// A live walk: a fix every three seconds, matched as it arrives.
    ///
    /// What the app actually does is re-match the tail of the walk each
    /// time, so the cost per update must stay well under the three seconds
    /// before the next one — and well under a frame, since it shares the
    /// phone with the map.
    func testALiveWalkKeepsUp() throws {
        var router = NetworkRouter(network: network, seed: 11)
        let clean = Scenarios.densify(
            router.route(metres: 2_000, from: GeoCoordinate(latitude: 40.6782,
                                                            longitude: -73.9680)),
            everyMetres: 4)
        let drifted = NetworkRouter.drifted(clean, metres: 9, seed: 11)
        var samples: [LocationSample] = []
        var time = Date(timeIntervalSince1970: 1_700_000_000).timeIntervalSince1970
        for point in drifted {
            samples.append(LocationSample(timestamp: time, latitude: point.latitude,
                                          longitude: point.longitude,
                                          horizontalAccuracy: 9, speed: 1.4, course: -1))
            time += 3
        }

        let matcher = MapMatcher(network: network)
        var explored = ExploredNetwork(network: network)
        // The last two minutes, which is what a live update re-matches.
        let window = 40
        let started = Date()
        var updates = 0
        for end in stride(from: window, to: samples.count, by: 1) {
            let tail = Array(samples[max(0, end - window)..<end])
            explored.add(matcher.match(tail))
            updates += 1
        }
        let each = Date().timeIntervalSince(started) / Double(max(1, updates))
        print(String(format: "SMOOTH live update: %.1f ms each, %d updates", each * 1000, updates))
        // Twelve milliseconds in debug, on a background thread, every few
        // seconds. The number that matters is that it is far under the gap
        // between fixes.
        XCTAssertLessThan(each, 0.1, "a live update must not hold the app up")
        XCTAssertGreaterThan(explored.metresWalked, 500, "and it must actually paint something")
    }

    /// A year of walking, matched from cold. This is the rebuild: what
    /// happens once when the rules change, not on every launch.
    func testAYearOfWalkingIsMatchedInReasonableTime() throws {
        let end = Date(timeIntervalSince1970: 1_700_000_000)
        let outings = TestPreset.oneYear.outings(endingOn: end, network: network)
        var samples: [LocationSample] = []
        for outing in outings { samples.append(contentsOf: outing.samples) }
        XCTAssertGreaterThan(samples.count, 50_000, "a year should be a lot of fixes")

        let matcher = MapMatcher(network: network)
        var explored = ExploredNetwork(network: network)
        let started = Date()
        explored.add(matcher.match(samples))
        let took = Date().timeIntervalSince(started)
        print(String(format: "SMOOTH a year: %d fixes in %.1f s (%.2f ms each), %.0f km walked, %d blocks",
                     samples.count, took, took / Double(samples.count) * 1000,
                     explored.metresWalked / 1000, explored.blocksFilled))
        // Debug, on a simulator: 83 s when this was written. An optimised
        // build is several times faster. It happens once, when the rules
        // change, and after it the cache carries on from where it left off.
        XCTAssertLessThan(took, 180, "a year must not take three minutes to lay down")
    }

    /// What a pan costs: the shapes the map asks for, over and over.
    func testPanningAsksForShapesQuickly() throws {
        let end = Date(timeIntervalSince1970: 1_700_000_000)
        let outings = TestPreset.realStreets.outings(endingOn: end, network: network)
        var samples: [LocationSample] = []
        for outing in outings { samples.append(contentsOf: outing.samples) }
        let matcher = MapMatcher(network: network)
        var explored = ExploredNetwork(network: network)
        explored.add(matcher.match(samples))

        let started = Date()
        let openings = explored.openings()
        let built = Date().timeIntervalSince(started)
        XCTAssertFalse(openings.isEmpty)
        print(String(format: "SMOOTH openings: %d shapes in %.0f ms", openings.count, built * 1000))
        XCTAssertLessThan(built, 5, "the shapes the map draws must be ready quickly")
        XCTAssertLessThan(Double(openings.count), 5_000,
                          "and there should not be one per sidewalk: a street and its "
                          + "sidewalks are one shape")

        // And the square metres, which the readout needs on every change.
        let counting = Date()
        let metres = explored.squareMetres
        let counted = Date().timeIntervalSince(counting)
        print(String(format: "SMOOTH counting: %.3f km2 in %.0f ms", metres / 1_000_000, counted * 1000))
        XCTAssertLessThan(counted, 5, "the figure must keep up with the map")
    }
}

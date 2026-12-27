import MapKit
import XCTest
@testable import Reach

/// The painted-streets overlay: that it keeps every stretch it is given,
/// and that it survives being read by MapKit's drawing threads while the
/// app adds new walking on the main one.
final class PaintedStreetsTests: XCTestCase {

    // MARK: - Helpers

    /// Somewhere in Brooklyn, as map points.
    private func point(_ latitude: Double, _ longitude: Double) -> MKMapPoint {
        MKMapPoint(CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
    }

    private func line(_ points: [MKMapPoint]) -> RouteLine {
        RouteLine(points: points, bounds: RouteBuilder.bounds(of: points))
    }

    /// A straight walk of `count` fixes from a starting point, three
    /// seconds and about four metres apart, which is a walking pace.
    private func walk(from latitude: Double, _ longitude: Double,
                      heading: Double, count: Int) -> RouteLine {
        let step = 0.000045           // ~5 m
        var points: [MKMapPoint] = []
        for index in 0..<count {
            let distance = Double(index) * step
            points.append(point(latitude + distance * cos(heading),
                                longitude + distance * sin(heading)))
        }
        return line(points)
    }

    private var everything: MKMapRect { .world }

    // MARK: - Nothing goes missing

    /// Two different stretches that the old identity could not tell apart.
    ///
    /// Runs used to be recognised by `count * 31 + Int(x)` of their first
    /// point. Map points are whole-number-sized at this scale, so two runs
    /// a few metres apart on the same meridian, with point counts differing
    /// by the right amount, produced the same number — and the second was
    /// dropped as a repeat of the first. Nothing about the drawing said so:
    /// a street was simply not there.
    func testTwoStretchesThatCollidedUnderTheOldIdentityAreBothKept() {
        // Same x to a whole map point, different lengths: exactly the
        // shape of the collision.
        let first = walk(from: 40.6800, -73.9800, heading: 0, count: 8)
        let second = walk(from: 40.7100, -73.9800, heading: 0, count: 8)

        // The old key, to show these two really did collide.
        func oldKey(_ line: RouteLine) -> Int {
            line.points.count &* 31 &+ Int(line.points[0].x)
        }
        XCTAssertEqual(oldKey(first), oldKey(second),
                       "the test is pointless unless these two collide under the old scheme")

        let overlay = SoftOverlay(lines: [first, second])
        let found = overlay.strokes(in: everything)
        XCTAssertEqual(Set(found.map(\.id)).count, found.count, "ids must be unique")
        XCTAssertEqual(found.count, overlay.allStrokes().count,
                       "a query over the whole world must return every stretch")
        XCTAssertGreaterThanOrEqual(found.count, 2, "both stretches must be drawn")
    }

    /// An hour of live updates, three seconds apart, the way the map is fed
    /// while you walk: 1,200 additions. Every stretch the overlay made must
    /// still be findable afterwards, from one query and from per-tile
    /// queries covering the same ground.
    func testAnHourOfLiveUpdatesLosesNothing() {
        let overlay = SoftOverlay()
        var latitude = 40.6750
        var longitude = -73.9850

        // Three seconds of walking is about four metres: two fixes.
        for tick in 0..<1_200 {
            // Turn a corner now and then, so the walk covers real ground
            // rather than one straight line.
            let heading = Double(tick / 40) * 0.7
            let leg = walk(from: latitude, longitude, heading: heading, count: 3)
            overlay.add([leg], over: 0)
            latitude = leg.points.last!.coordinate.latitude
            longitude = leg.points.last!.coordinate.longitude
        }

        let all = overlay.allStrokes()
        XCTAssertFalse(all.isEmpty)
        XCTAssertEqual(Set(all.map(\.id)).count, all.count, "ids must be unique")

        // One query over everything finds everything.
        let whole = overlay.strokes(in: everything)
        XCTAssertEqual(Set(whole.map(\.id)), Set(all.map(\.id)),
                       "a query over the whole world dropped \(all.count - whole.count) stretches")

        // And so does asking tile by tile over the walked ground, which is
        // how the map actually asks.
        guard let walked = overlay.walkedRect else { return XCTFail("nothing walked") }
        var byTile = Set<Int>()
        let across = 8.0
        let tileWidth = walked.width / across, tileHeight = walked.height / across
        for column in 0..<Int(across) {
            for row in 0..<Int(across) {
                let tile = MKMapRect(x: walked.minX + Double(column) * tileWidth,
                                     y: walked.minY + Double(row) * tileHeight,
                                     width: tileWidth, height: tileHeight)
                // The renderer pads its lookup; so does this.
                for stroke in overlay.strokes(in: tile.insetBy(dx: -tileWidth, dy: -tileHeight)) {
                    byTile.insert(stroke.id)
                }
            }
        }
        XCTAssertEqual(byTile, Set(all.map(\.id)),
                       "tile-by-tile drawing would have missed \(all.count - byTile.count) stretches")
    }

    /// Walking the same street again must not multiply the stretches kept:
    /// that is the whole reason a year of commuting stays drawable.
    func testWalkingTheSameStreetAgainAddsNothing() {
        let route = walk(from: 40.6700, -73.9800, heading: 0.4, count: 200)
        let overlay = SoftOverlay(lines: [route])
        let afterOnce = overlay.allStrokes().reduce(0) { $0 + $1.points.count }

        for _ in 0..<20 { overlay.add([route], over: 0) }
        let afterTwenty = overlay.allStrokes().reduce(0) { $0 + $1.points.count }

        XCTAssertEqual(afterOnce, afterTwenty,
                       "the same street walked twenty times must be kept once")
    }

    /// Zoomed all the way out, MapKit asks one tile for the whole world.
    /// The bucket grid is 16,384 cells across at that size — a quarter of
    /// a billion of them — so the lookup has to go through the buckets
    /// that exist instead of walking the grid. If it ever walks the grid
    /// again this test will not finish.
    func testTheWholeWorldIsCheapToAskFor() {
        var lines: [RouteLine] = []
        for index in 0..<200 {
            lines.append(walk(from: 40.650 + Double(index % 20) * 0.003,
                              -74.010 + Double(index / 20) * 0.003,
                              heading: Double(index) * 0.4, count: 40))
        }
        let overlay = SoftOverlay(lines: lines)
        XCTAssertLessThan(overlay.strokeBucketCount, 1_000,
                          "the test assumes far fewer buckets than grid cells")

        let began = Date()
        let whole = overlay.strokes(in: .world)
        let took = Date().timeIntervalSince(began)

        XCTAssertEqual(Set(whole.map(\.id)), Set(overlay.allStrokes().map(\.id)),
                       "asking for the world must still find everything")
        XCTAssertLessThan(took, 1.0, "the world took \(took)s, so it is walking the grid")
    }

    // MARK: - A new user

    /// An overlay with no walking in it says so, which is what lets the
    /// map notice that the first walk needs a renderer of its own.
    func testAnEmptyOverlaySaysItIsEmpty() {
        let overlay = SoftOverlay()
        XCTAssertTrue(overlay.isEmpty)
        XCTAssertNil(overlay.walkedRect)
        XCTAssertTrue(overlay.strokes(in: everything).isEmpty)

        overlay.add([walk(from: 40.68, -73.98, heading: 0, count: 10)], over: 0)
        XCTAssertFalse(overlay.isEmpty)
        XCTAssertNotNil(overlay.walkedRect)
    }

    // MARK: - Threads

    /// MapKit draws tiles on its own threads while the app adds walking on
    /// the main one. Run with Thread Sanitizer, this is the check that the
    /// two cannot tear the overlay's state between them.
    ///
    /// It mimics the real shape of it: a year of walking already loaded,
    /// new lines arriving every few milliseconds, and several readers
    /// asking for different parts of the city at once, as panning and
    /// zooming do.
    func testConcurrentDrawingAndWalking() {
        // A year: 500 outings spread over the borough.
        var year: [RouteLine] = []
        for index in 0..<500 {
            let latitude = 40.650 + Double(index % 25) * 0.0025
            let longitude = -74.010 + Double(index / 25) * 0.0025
            year.append(walk(from: latitude, longitude,
                             heading: Double(index) * 0.3, count: 60))
        }
        let overlay = SoftOverlay(lines: year)
        XCTAssertGreaterThan(overlay.strokePointCount, 0)

        let walked = overlay.walkedRect!
        let finished = expectation(description: "stress finished")
        finished.expectedFulfillmentCount = 5

        // The writer: new walking, the way catching up adds it.
        DispatchQueue.main.async {
            for index in 0..<300 {
                let leg = self.walk(from: 40.700 + Double(index) * 0.00008,
                                    -73.950,
                                    heading: Double(index) * 0.1, count: 8)
                overlay.add([leg], over: 0)
                usleep(200)
            }
            finished.fulfill()
        }

        // The readers: tiles, at the zooms the map uses, from all over.
        for reader in 0..<4 {
            DispatchQueue.global(qos: .userInitiated).async {
                var generator = SystemRandomNumberGenerator()
                for _ in 0..<400 {
                    let fraction = Double.random(in: 0.02...1.0, using: &generator)
                    let width = walked.width * fraction
                    let height = walked.height * fraction
                    let rect = MKMapRect(
                        x: walked.minX + Double.random(in: 0...1, using: &generator) * walked.width,
                        y: walked.minY + Double.random(in: 0...1, using: &generator) * walked.height,
                        width: width, height: height)
                    _ = overlay.strokes(in: rect, coarse: reader % 2 == 0)
                    _ = overlay.lines(in: rect)
                    _ = overlay.isAnimating
                    _ = overlay.walkedRect
                    _ = overlay.strokePointCount
                }
                finished.fulfill()
            }
        }

        wait(for: [finished], timeout: 120)

        // And it is still coherent afterwards.
        let all = overlay.allStrokes()
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
        XCTAssertEqual(Set(overlay.strokes(in: everything).map(\.id)), Set(all.map(\.id)))
    }

    /// The same, with lines that paint themselves in: `isAnimating` has a
    /// side effect — it folds the finished paint into the cached stretches
    /// — so it is a writer as much as a reader, and it is called from the
    /// drawing threads.
    func testConcurrentAnimationSettling() {
        let overlay = SoftOverlay(lines: [walk(from: 40.68, -73.98, heading: 0, count: 50)])
        let finished = expectation(description: "stress finished")
        finished.expectedFulfillmentCount = 4

        DispatchQueue.main.async {
            for index in 0..<60 {
                overlay.add([self.walk(from: 40.69 + Double(index) * 0.0002, -73.97,
                                       heading: 1.1, count: 10)], over: 0.05)
                usleep(2_000)
            }
            finished.fulfill()
        }
        for _ in 0..<3 {
            DispatchQueue.global(qos: .userInitiated).async {
                for _ in 0..<2_000 {
                    _ = overlay.isAnimating
                    _ = overlay.strokes(in: .world)
                    _ = overlay.lines(in: .world)
                }
                finished.fulfill()
            }
        }
        wait(for: [finished], timeout: 120)

        let all = overlay.allStrokes()
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
    }
}

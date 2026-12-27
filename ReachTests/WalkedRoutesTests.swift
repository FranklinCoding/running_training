import MapKit
import SwiftData
import XCTest
@testable import Reach
@testable import ReachCore

/// What the map reads out of the store, and what happens when the store
/// underneath it is replaced — which is what test mode does every time a
/// preset is built, a path is drawn or the data is cleared.
@MainActor
final class WalkedRoutesTests: XCTestCase {

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([PointBatch.self, ExploredCell.self, RecorderLogEntry.self])
        return try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
    }

    /// A walk of `count` fixes, a few metres and three seconds apart,
    /// starting at a given time.
    private func samples(from latitude: Double, _ longitude: Double,
                         startingAt start: TimeInterval, count: Int) -> [LocationSample] {
        (0..<count).map { index in
            LocationSample(timestamp: start + Double(index) * 3,
                           latitude: latitude + Double(index) * 0.00005,
                           longitude: longitude,
                           horizontalAccuracy: 8,
                           speed: 1.4,
                           course: 0)
        }
    }

    /// Writes fixes the way the recorder does, through the real store.
    private func write(_ samples: [LocationSample], to store: RecordingStore) {
        for sample in samples { store.append(sample) }
        store.flush()
        store.save()
    }

    // MARK: - A store that is swapped underneath

    /// Clearing the test data does not empty the store object; it makes a
    /// new one. A `WalkedRoutes` built against the old one is reading a
    /// store nothing writes to any more, so it would go on showing the
    /// last preset's map for ever. Reloading against the new one is what
    /// the app now does, and this is that reload.
    func testReloadingPicksUpAStoreThatWasReplaced() async throws {
        let container = try makeContainer()
        let first = RecordingStore(context: ModelContext(container))
        write(samples(from: 40.6800, -73.9800, startingAt: 1_700_000_000, count: 40), to: first)

        let routes = WalkedRoutes(container: container, store: first)
        await routes.load()
        let before = try XCTUnwrap(routes.overlay)
        XCTAssertFalse(before.isEmpty, "the first store's walking should be drawn")
        let firstRect = try XCTUnwrap(before.walkedRect)

        // What clearing does: everything deleted, and a brand new store
        // object over the same container.
        let context = ModelContext(container)
        try context.delete(model: PointBatch.self)
        try context.save()
        let second = RecordingStore(context: ModelContext(container))
        write(samples(from: 40.7400, -73.9900, startingAt: 1_700_100_000, count: 40), to: second)

        await routes.reload()
        let after = try XCTUnwrap(routes.overlay)
        XCTAssertFalse(after.isEmpty)
        let secondRect = try XCTUnwrap(after.walkedRect)
        XCTAssertFalse(secondRect.intersects(firstRect),
                       "the map is still showing the walking from the store that was replaced")
    }

    // MARK: - A new user's first walk

    /// A brand new install loads an overlay with nothing in it. MapKit
    /// stops asking a renderer whose first draw produced nothing, so the
    /// first walk has to arrive in a *different* overlay object — the map
    /// swaps the old one out and builds a renderer whose first draw has
    /// the walk in it. Catching up has to hand one over.
    func testTheFirstWalkArrivesInAFreshOverlay() async throws {
        let container = try makeContainer()
        let store = RecordingStore(context: ModelContext(container))

        let routes = WalkedRoutes(container: container, store: store)
        await routes.load()
        let empty = try XCTUnwrap(routes.overlay)
        XCTAssertTrue(empty.isEmpty, "a new user has nothing to draw")

        // The first walk, arriving while the app is open.
        write(samples(from: 40.6750, -73.9850, startingAt: Date().timeIntervalSince1970 - 60,
                      count: 30), to: store)
        routes.catchUp()

        let drawn = try XCTUnwrap(routes.overlay)
        XCTAssertFalse(drawn.isEmpty, "the first walk must be drawn")
        XCTAssertFalse(drawn === empty,
                       "it must be a new overlay, or MapKit never asks for it to be drawn")
    }

    /// Once there is something on the map, catching up adds to the overlay
    /// in place — swapping it every three seconds would throw away every
    /// tile MapKit has drawn.
    func testLaterWalksAddToTheSameOverlay() async throws {
        let container = try makeContainer()
        let store = RecordingStore(context: ModelContext(container))
        let now = Date().timeIntervalSince1970
        write(samples(from: 40.6750, -73.9850, startingAt: now - 600, count: 30), to: store)

        let routes = WalkedRoutes(container: container, store: store)
        await routes.load()
        let overlay = try XCTUnwrap(routes.overlay)
        XCTAssertFalse(overlay.isEmpty)
        let linesBefore = overlay.lineCount

        write(samples(from: 40.6900, -73.9700, startingAt: now - 60, count: 30), to: store)
        routes.catchUp()

        XCTAssertTrue(routes.overlay === overlay, "the overlay object must be kept")
        XCTAssertGreaterThan(overlay.lineCount, linesBefore, "the new walking must be added")
    }

    /// Catching up twice with nothing new in between must not draw the
    /// same walk twice.
    func testCatchingUpTwiceDoesNotDrawTheSameWalkAgain() async throws {
        let container = try makeContainer()
        let store = RecordingStore(context: ModelContext(container))
        let now = Date().timeIntervalSince1970
        write(samples(from: 40.6750, -73.9850, startingAt: now - 600, count: 30), to: store)

        let routes = WalkedRoutes(container: container, store: store)
        await routes.load()
        let overlay = try XCTUnwrap(routes.overlay)

        write(samples(from: 40.6900, -73.9700, startingAt: now - 60, count: 30), to: store)
        routes.catchUp()
        let afterFirst = overlay.lineCount
        for _ in 0..<5 { routes.catchUp() }

        XCTAssertEqual(overlay.lineCount, afterFirst,
                       "polling with nothing new must add nothing")
    }
}

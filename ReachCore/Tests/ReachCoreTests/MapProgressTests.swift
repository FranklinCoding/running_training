import XCTest
@testable import ReachCore

/// The percentages must be the map, divided by the same kind of thing as
/// themselves.
final class MapProgressTests: XCTestCase {
    private func city() throws -> (Geography, OpenableGround, StreetNetwork) {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Reach/Resources")
        let geography = try Geography(data: Data(contentsOf:
            root.appendingPathComponent("Geography.bin")))
        let openable = try OpenableGround(data: Data(contentsOf:
            root.appendingPathComponent("Openable.bin")))
        let network = try BundledNetwork.required()
        return (geography, openable, network)
    }

    /// Every place that has streets in it has something to open, and the
    /// figure is sane: more than a few square metres, less than the place.
    func testEveryWalkablePlaceHasGroundToOpen() throws {
        let (geography, openable, _) = try city()
        var walkable = 0, blank = 0
        for borough in geography.boroughs {
            for area in geography.areas(in: borough.id) {
                if let metres = openable.squareMetres(of: area.code) {
                    walkable += 1
                    XCTAssertGreaterThan(metres, 1_000,
                                         "\(area.name) should have real ground to open")
                    // Never more to open than the place is. The openable
                    // ground is a subset of its land, so a neighbourhood
                    // cannot be asked to walk more than it has.
                    XCTAssertLessThanOrEqual(metres, area.squareKilometres * 1_000_000 * 1.25,
                                             "\(area.name) should not have more to open "
                                             + "than it has ground")
                } else {
                    blank += 1
                }
            }
        }
        XCTAssertGreaterThan(walkable, 200, "most of the city should be walkable")
        XCTAssertLessThan(blank, 25, "only water and runways should have nothing to walk")
    }

    /// Walking everything there is to walk in a neighbourhood reaches 100%,
    /// and no further.
    ///
    /// This is the whole point of dividing by what can be opened rather
    /// than by the land: against the land, walking every street in Park
    /// Slope comes to about a third, and the number never moves again
    /// however much you walk.
    func testWalkingEverythingReachesAHundredPercent() throws {
        let (geography, openable, network) = try city()
        // Somewhere small and ordinary, with streets.
        let area = try XCTUnwrap(geography.boroughs.flatMap { geography.areas(in: $0.id) }
            .filter { openable.squareMetres(of: $0.code) != nil && $0.kind != .park }
            .min { ($0.squareKilometres) < ($1.squareKilometres) })

        // Walk every street in it, by laying the whole network down and
        // keeping what falls inside.
        var explored = ExploredNetwork(network: network)
        var runs: [MapMatcher.Run] = []
        for index in 0..<network.edges.count {
            let edge = network.edges[index]
            guard edge.parent < 0 || edge.parent == Int32(index) else { continue }
            // Any part of the street inside the place counts as a street
            // in the place. Picking by one end alone left out every street
            // that runs along the boundary, which in a neighbourhood this
            // small is most of them.
            let points = network.points(of: Int32(index))
            let inside = points.contains { point in
                guard let cell = H3.cell(at: point) else { return false }
                return geography.area(of: cell)?.code == area.code
            }
            guard inside else { continue }
            runs.append(MapMatcher.Run(edge: Int32(index), from: 0, to: edge.length))
        }
        try XCTSkipIf(runs.count < 20, "no streets found in \(area.name)")
        explored.add([MapMatcher.Leg(runs: runs, openGround: [], started: 0, ended: 0,
                                     confidence: 1)])

        let progress = MapProgress.measure(opened: explored.openedCells(),
                                           geography: geography, openable: openable)
        let place = try XCTUnwrap(progress.boroughs.flatMap { $0.neighborhoods + $0.parks }
            .first { $0.code == area.code })
        XCTAssertGreaterThan(place.fraction, 0.9,
                             "\(area.name): walking every street should all but finish it, "
                             + "got \(Int(place.fraction * 100))%")
        XCTAssertLessThanOrEqual(place.fraction, 1.0, "and never pass 100%")
    }

    /// Nothing anywhere goes over 100%, even when the walking spills over
    /// boundaries and onto ground that is not a street at all.
    func testNothingGoesOverAHundredPercent() throws {
        let (geography, openable, network) = try city()
        var explored = ExploredNetwork(network: network)
        var runs: [MapMatcher.Run] = []
        for index in stride(from: 0, to: network.edges.count, by: 7) {
            let edge = network.edges[index]
            runs.append(MapMatcher.Run(edge: Int32(index), from: 0, to: edge.length))
        }
        // And a long walk over open ground, which belongs to no street.
        let ground = (0..<200).map {
            GeoCoordinate(latitude: 40.66 + Double($0) * 0.0001, longitude: -73.97)
        }
        explored.add([MapMatcher.Leg(runs: runs, openGround: [ground], started: 0, ended: 0,
                                     confidence: 1)])

        let progress = MapProgress.measure(opened: explored.openedCells(),
                                           geography: geography, openable: openable)
        XCTAssertLessThanOrEqual(progress.fraction, 1.0, "the city cannot pass 100%")
        for borough in progress.boroughs {
            XCTAssertLessThanOrEqual(borough.fraction, 1.0, "\(borough.name) cannot pass 100%")
            for place in borough.neighborhoods + borough.parks {
                XCTAssertLessThanOrEqual(place.fraction, 1.0, "\(place.name) cannot pass 100%")
                XCTAssertGreaterThanOrEqual(place.fraction, 0)
            }
        }
    }

    /// A square counted for a neighbourhood is counted for its borough and
    /// for the city too: one number, shared out, not three guesses.
    func testThePartsAddUpToTheWhole() throws {
        let (geography, openable, network) = try city()
        var explored = ExploredNetwork(network: network)
        var runs: [MapMatcher.Run] = []
        for index in stride(from: 0, to: network.edges.count, by: 23) {
            runs.append(MapMatcher.Run(edge: Int32(index), from: 0,
                                       to: network.edges[index].length))
        }
        explored.add([MapMatcher.Leg(runs: runs, openGround: [], started: 0, ended: 0,
                                     confidence: 1)])
        let progress = MapProgress.measure(opened: explored.openedCells(),
                                           geography: geography, openable: openable)
        for borough in progress.boroughs {
            let parts = (borough.neighborhoods + borough.parks)
                .reduce(0) { $0 + $1.openedSquareMetres }
            XCTAssertEqual(parts, borough.openedSquareMetres, accuracy: 1,
                           "\(borough.name): its places should add up to it")
        }
        let boroughs = progress.boroughs.reduce(0) { $0 + $1.openedSquareMetres }
        XCTAssertEqual(boroughs, progress.cityOpenedSquareMetres, accuracy: 1,
                       "the boroughs should add up to the city")
        XCTAssertLessThanOrEqual(progress.cityOpenedSquareMetres, progress.openedSquareMetres,
                                 "and the city is never more than everything")
    }
}

/// A walk opens a few acres, which is zero square miles to two decimals.
/// A figure that always reads "0.00" is worse than no figure.
final class GroundWordingTests: XCTestCase {
    func testAWalksWorthOfGroundIsNotRoundedAway() {
        // Two kilometres of street at the width the map opens them.
        let aWalk = 2_000.0 * 14
        XCTAssertTrue(Units.isSmall(squareMetres: aWalk),
                      "a walk should be printed in acres, not square miles")
        let acres = Units.smallArea(squareMetres: aWalk, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(acres.symbol, "ACRES")
        XCTAssertEqual(acres.value, 6.9, accuracy: 0.1)
    }

    func testABoroughIsPrintedInTheBigUnit() {
        let brooklyn = 180_000_000.0
        XCTAssertFalse(Units.isSmall(squareMetres: brooklyn))
        let miles = Units.area(squareMetres: brooklyn, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(miles.value, 69.5, accuracy: 0.5)
    }

    func testMetricGetsHectares() {
        let acres = Units.smallArea(squareMetres: 30_000, locale: Locale(identifier: "fr_FR"))
        XCTAssertEqual(acres.symbol, "HA")
        XCTAssertEqual(acres.value, 3, accuracy: 0.001)
    }
}

/// Every figure the screens show has to come from the same squares, or
/// the page says "0.42 mi²" next to a percentage worked out from a
/// different 0.16 mi² and the reader is right to distrust both.
final class OneMeasurementTests: XCTestCase {
    func testTheDayFiguresAgreeWithTheTotal() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Reach/Resources")
        let geography = try Geography(data: Data(contentsOf:
            root.appendingPathComponent("Geography.bin")))
        let openable = try OpenableGround(data: Data(contentsOf:
            root.appendingPathComponent("Openable.bin")))
        let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_700_000_000))
        var squares: [MapProgress.OpenedSquare] = []
        var seen = Set<H3Cell>()
        // Three days of walking, each a different amount.
        for (index, count) in [40, 120, 70].enumerated() {
            var made = 0
            var latitude = 40.670
            while made < count {
                latitude += 0.0004
                let cell = H3.cell(at: GeoCoordinate(latitude: latitude, longitude: -73.98),
                                   resolution: 11)
                if let cell, seen.insert(cell).inserted {
                    squares.append(MapProgress.OpenedSquare(
                        cell: cell,
                        firstOpened: day.addingTimeInterval(Double(index) * 86_400)))
                    made += 1
                }
            }
        }
        let progress = MapProgress.measure(opened: squares, geography: geography,
                                           openable: openable)

        XCTAssertEqual(progress.daysWithNewGround, 3)
        XCTAssertEqual(progress.firstDay, day)
        let best = try XCTUnwrap(progress.bestDay)
        XCTAssertEqual(best.date, day.addingTimeInterval(86_400), "the 120-square day")

        // The best day cannot be more than everything, and the days have
        // to add up to the whole.
        XCTAssertLessThanOrEqual(best.squareMetres, progress.openedSquareMetres)
        let grid = ExploredNetwork.countingGrid * ExploredNetwork.countingGrid
        XCTAssertEqual(progress.openedSquareMetres, Double(squares.count) * grid, accuracy: 0.001)
        XCTAssertEqual(best.squareMetres, 120 * grid, accuracy: 0.001)
    }
}

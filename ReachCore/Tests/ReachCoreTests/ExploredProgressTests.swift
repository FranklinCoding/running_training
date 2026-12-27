import XCTest
@testable import ReachCore

/// Turning stored hexagons into percentages, and the three rules that must
/// hold however odd the walking was.
final class ExploredProgressTests: XCTestCase {

    private var geography: Geography { GeographyTests.geography }

    private func cell(_ latitude: Double, _ longitude: Double) -> H3Cell {
        H3.cell(at: GeoCoordinate(latitude: latitude, longitude: longitude))!
    }

    private func visited(_ cells: [H3Cell], on day: Date = Date()) -> [ExploredProgress.VisitedCell] {
        cells.map { ExploredProgress.VisitedCell(cell: $0, firstVisited: day) }
    }

    // MARK: - Exactly one borough

    func testAHexagonCountsTowardsOneBoroughAndNoOther() {
        let walked = visited([cell(40.6670, -73.9830),    // Park Slope
                              cell(40.7580, -73.9855),    // Times Square
                              cell(40.8296, -73.9262)])   // Yankee Stadium
        let progress = ExploredProgress(cells: walked, geography: geography)

        XCTAssertEqual(progress.boroughs.reduce(0) { $0 + $1.hexagons }, 3)
        XCTAssertEqual(progress.borough("brooklyn")?.hexagons, 1)
        XCTAssertEqual(progress.borough("manhattan")?.hexagons, 1)
        XCTAssertEqual(progress.borough("bronx")?.hexagons, 1)
        XCTAssertEqual(progress.borough("queens")?.hexagons, 0)
        XCTAssertEqual(progress.hexagonsOutsideEveryArea, 0)
    }

    // MARK: - Ground that is nowhere

    /// A bridge is somewhere you went. It is in the total and in the square
    /// mileage, and in no borough's numerator — so it can never make a
    /// percentage bigger.
    func testBridgesCountAsExploredButLiftNoPercentage() {
        let onLand = [cell(40.6670, -73.9830)]
        let overWater = [cell(40.6066, -74.0447),         // middle of the Verrazzano
                         cell(40.7061, -73.9969),         // middle of the Brooklyn Bridge
                         cell(40.7480, -74.0150)]         // the Hudson, off Chelsea

        let landOnly = ExploredProgress(cells: visited(onLand), geography: geography)
        let both = ExploredProgress(cells: visited(onLand + overWater), geography: geography)

        XCTAssertEqual(both.hexagons, 4, "everything walked is counted")
        XCTAssertEqual(both.hexagonsOutsideEveryArea, 3)
        XCTAssertEqual(both.borough("brooklyn")?.hexagons, landOnly.borough("brooklyn")?.hexagons,
                       "water and bridges must not be added to a borough")
        XCTAssertEqual(both.cityFraction, landOnly.cityFraction, accuracy: 1e-12,
                       "the city percentage must not move")
    }

    /// Walking nothing but bridges: explored ground, and nought per cent of
    /// everywhere.
    func testNothingButBridgesIsNoughtPerCent() {
        let progress = ExploredProgress(cells: visited([cell(40.6066, -74.0447),
                                                        cell(40.7061, -73.9969)]),
                                        geography: geography)
        XCTAssertEqual(progress.hexagons, 2)
        XCTAssertEqual(progress.cityFraction, 0)
        for borough in progress.boroughs { XCTAssertEqual(borough.fraction, 0) }
    }

    // MARK: - Nothing over 100%

    /// Every hexagon of Manhattan, and then the same ones again, and then a
    /// handful of bridges on top. Still 100%, never more.
    func testWalkingEverythingIsOneHundredPerCentAndNotAnInchMore() {
        // Every hexagon the geography holds for one small area, twice over,
        // plus ground that belongs to nowhere.
        guard let area = geography.areas
            .filter({ $0.boroughCode == 1 })
            .min(by: { $0.hexagonTotal < $1.hexagonTotal }) else { return XCTFail("no areas") }

        // Reconstructed from the outline: every hexagon whose centre is in
        // the area, which is exactly how the totals were built.
        var cells: [H3Cell] = []
        for ring in area.rings {
            cells.append(contentsOf: H3.cells(covering: ring))
        }
        cells = cells.filter { geography.area(of: $0)?.code == area.code }
        XCTAssertFalse(cells.isEmpty)

        let doubled = cells + cells + [cell(40.7061, -73.9969)]
        let progress = ExploredProgress(cells: visited(doubled), geography: geography)

        for borough in progress.boroughs {
            XCTAssertLessThanOrEqual(borough.fraction, 1.0, "\(borough.name) went over 100%")
            for place in borough.everywhere {
                XCTAssertLessThanOrEqual(place.fraction, 1.0, "\(place.name) went over 100%")
            }
        }
        XCTAssertLessThanOrEqual(progress.cityFraction, 1.0)
    }

    // MARK: - Parks

    func testParksCountTowardsTheirBoroughButAreListedApart() {
        let progress = ExploredProgress(cells: visited([cell(40.6552, -73.9690)]),  // Prospect Park
                                        geography: geography)
        let brooklyn = try! XCTUnwrap(progress.borough("brooklyn"))

        XCTAssertEqual(brooklyn.hexagons, 1, "a park counts towards its borough")
        XCTAssertTrue(brooklyn.parks.contains { $0.name == "Prospect Park" && $0.hexagons == 1 })
        XCTAssertFalse(brooklyn.neighborhoods.contains { $0.name == "Prospect Park" },
                       "a park must not be listed among the neighbourhoods")
        XCTAssertTrue(brooklyn.neighborhoods.allSatisfy { $0.kind != .park })
    }

    // MARK: - What the last walk added

    func testTheLastWalkIsTheMostRecentDayNewGroundWasReached() {
        let calendar = Calendar(identifier: .gregorian)
        let sunday = Date(timeIntervalSince1970: 1_767_000_000)
        let earlier = sunday.addingTimeInterval(-6 * 24 * 3_600)

        let cells = [ExploredProgress.VisitedCell(cell: cell(40.6670, -73.9830), firstVisited: earlier),
                     ExploredProgress.VisitedCell(cell: cell(40.6680, -73.9840), firstVisited: sunday),
                     ExploredProgress.VisitedCell(cell: cell(40.6690, -73.9850), firstVisited: sunday)]

        // Three days later: the last walk is still Sunday's.
        let progress = ExploredProgress(cells: cells, geography: geography, calendar: calendar,
                                        asOf: sunday.addingTimeInterval(3 * 24 * 3_600))
        XCTAssertEqual(progress.hexagonsOnLastWalk, 2)
        XCTAssertEqual(progress.lastWalkDay, calendar.startOfDay(for: sunday))
        XCTAssertEqual(progress.borough("brooklyn")?.hexagonsOnLastWalk, 2)
        XCTAssertEqual(progress.borough("brooklyn")?.hexagons, 3)
    }

    // MARK: - The nearest one you have never been to

    func testTheNearestUnvisitedIsANeighborhoodYouHaveNotWalked() {
        let progress = ExploredProgress(cells: visited([cell(40.6670, -73.9830)]),  // Park Slope
                                        geography: geography)
        let brooklyn = try! XCTUnwrap(progress.borough("brooklyn"))
        let nearest = try! XCTUnwrap(brooklyn.nearestUnvisited)

        XCTAssertEqual(nearest.kind, .neighborhood, "it should suggest somewhere people live")
        XCTAssertNotEqual(nearest.name, "Park Slope")
        XCTAssertEqual(brooklyn.neighborhoods.first { $0.area.code == nearest.code }?.hexagons, 0)
        // Next door, not across the borough.
        XCTAssertLessThan(try XCTUnwrap(brooklyn.nearestUnvisitedDistance), 4_000)
    }

    func testAnEmptyHistoryIsAllZerosAndNoCrash() {
        let progress = ExploredProgress(cells: [], geography: geography)
        XCTAssertEqual(progress.hexagons, 0)
        XCTAssertEqual(progress.cityFraction, 0)
        XCTAssertNil(progress.lastWalkDay)
        XCTAssertNil(progress.busiestBorough)
        XCTAssertEqual(progress.boroughs.count, 5)
        for borough in progress.boroughs {
            XCTAssertEqual(borough.fraction, 0)
            XCTAssertNotNil(borough.nearestUnvisited, "\(borough.name) should still suggest somewhere")
        }
    }

    // MARK: - Small numbers

    /// A kilometre of walking is about 28 hexagons, and the brief asks that
    /// this not read as zero. Two decimals is what makes it visible.
    func testAShortWalkIsNotRoundedAwayToZero() {
        var cells: [H3Cell] = []
        var latitude = 40.6670
        for _ in 0..<28 {
            cells.append(cell(latitude, -73.9830))
            latitude += 0.00035
        }
        let progress = ExploredProgress(cells: visited(cells), geography: geography)
        let brooklyn = try! XCTUnwrap(progress.borough("brooklyn"))
        let percent = brooklyn.fraction * 100

        XCTAssertGreaterThan(percent, 0)
        XCTAssertLessThan(percent, 0.1)
        XCTAssertNotEqual(String(format: "%.2f", percent), "0.00",
                          "a kilometre of walking must not show as 0.00%")
    }
}

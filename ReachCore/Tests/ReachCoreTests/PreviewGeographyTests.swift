import XCTest
@testable import ReachCore

#if DEBUG
/// `PreviewGeography` is provisional by design: these tests pin down that its
/// arithmetic is self-consistent, not that its boundaries are right. Stage 3
/// replaces it with NYC Open Data's tabulation areas and its own tests.
final class PreviewGeographyTests: XCTestCase {
    private func cell(_ latitude: Double, _ longitude: Double, daysAgo: Double = 30) -> PreviewGeography.VisitedCell {
        let cell = H3.cell(at: GeoCoordinate(latitude: latitude, longitude: longitude))!
        return PreviewGeography.VisitedCell(cell: cell, firstVisited: Date().addingTimeInterval(-daysAgo * 86_400))
    }

    func testEveryNeighborhoodBelongsToABoroughThatExists() {
        for area in PreviewGeography.neighborhoods {
            XCTAssertNotNil(PreviewGeography.borough(area.boroughID), "\(area.name) has no borough")
        }
        // And every borough has somewhere in it to walk.
        for borough in PreviewGeography.boroughs {
            XCTAssertFalse(PreviewGeography.neighborhoods(in: borough.id).isEmpty, borough.name)
        }
    }

    func testNeighborhoodIdentifiersAreUnique() {
        let ids = PreviewGeography.neighborhoods.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    func testLandmarksLandInTheRightBorough() {
        // Coarse, public landmarks, one per borough.
        let cases: [(String, Double, Double)] = [
            ("manhattan", 40.7549, -73.9840),      // Midtown
            ("brooklyn", 40.6782, -73.9680),       // Prospect Heights
            ("queens", 40.7644, -73.9235),         // Astoria
            ("bronx", 40.8610, -73.8900),          // Fordham
            ("staten-island", 40.6430, -74.0760),  // St. George
        ]
        for (expected, latitude, longitude) in cases {
            let found = PreviewGeography.borough(at: GeoCoordinate(latitude: latitude, longitude: longitude))
            XCTAssertEqual(found.id, expected)
        }
    }

    func testAPointFarFromEveryNeighborhoodStillGetsABorough() {
        // Mid-Queens, well outside every circle.
        let found = PreviewGeography.borough(at: GeoCoordinate(latitude: 40.7300, longitude: -73.8600))
        XCTAssertEqual(found.id, "queens")
    }

    func testBoroughTotalsAreInTheRightOrderOfMagnitude() {
        // 59.1 km² of Manhattan over ~2,150 m² a cell is about 27,000 cells.
        XCTAssertEqual(Double(PreviewGeography.manhattan.hexagonTotal), 27_500, accuracy: 3_000)
        // And the boroughs rank by area the way the published figures do.
        let totals = PreviewGeography.boroughs.map(\.hexagonTotal)
        XCTAssertEqual(totals.max(), PreviewGeography.queens.hexagonTotal)
        XCTAssertEqual(totals.min(), PreviewGeography.manhattan.hexagonTotal)
    }

    func testProgressCountsEveryCellExactlyOnce() {
        let cells = [cell(40.7549, -73.9840), cell(40.7550, -73.9841),
                     cell(40.6782, -73.9680), cell(40.8610, -73.8900)]
        let progress = PreviewGeography.progress(for: cells)
        XCTAssertEqual(progress.reduce(0) { $0 + $1.hexagons }, cells.count)
        XCTAssertEqual(progress.first { $0.id == "manhattan" }?.hexagons, 2)
        XCTAssertEqual(progress.first { $0.id == "brooklyn" }?.hexagons, 1)
    }

    func testAFractionNeverExceedsOne() {
        // Far more cells in one circle than the circle can hold.
        var cells: [PreviewGeography.VisitedCell] = []
        for i in 0..<400 {
            cells.append(cell(40.6782 + Double(i) * 0.00005, -73.9680))
        }
        let brooklyn = PreviewGeography.progress(for: cells).first { $0.id == "brooklyn" }!
        XCTAssertLessThanOrEqual(brooklyn.fraction, 1)
        for area in brooklyn.neighborhoods {
            XCTAssertLessThanOrEqual(area.fraction, 1, area.name)
        }
    }

    func testNeighborhoodsComeBackMostExploredFirst() {
        let cells = [cell(40.6782, -73.9680), cell(40.6783, -73.9681), cell(40.7081, -73.9571)]
        let brooklyn = PreviewGeography.progress(for: cells).first { $0.id == "brooklyn" }!
        XCTAssertEqual(brooklyn.neighborhoods.first?.name, "Prospect Heights")
        XCTAssertEqual(brooklyn.neighborhoods.map(\.hexagons), brooklyn.neighborhoods.map(\.hexagons).sorted(by: >))
    }

    func testTheNearestUnvisitedNeighborhoodIsUnvisitedAndNearby() {
        let brooklyn = PreviewGeography.progress(for: [cell(40.6782, -73.9680)]).first { $0.id == "brooklyn" }!
        let suggestion = try! XCTUnwrap(brooklyn.nearestUnvisited)
        XCTAssertEqual(brooklyn.neighborhoods.first { $0.id == suggestion.id }?.hexagons, 0)
        // Park Slope is next door; Coney Island is not.
        XCTAssertEqual(suggestion.name, "Park Slope")
    }

    func testAnEmptyHistoryStillDescribesEveryBorough() {
        let progress = PreviewGeography.progress(for: [])
        XCTAssertEqual(progress.count, 5)
        XCTAssertTrue(progress.allSatisfy { $0.hexagons == 0 && $0.fraction == 0 })
        XCTAssertTrue(progress.allSatisfy { $0.nearestUnvisited != nil })
    }

    func testThisWeekCountsOnlyTheLastSevenDays() {
        let cells = [cell(40.6782, -73.9680, daysAgo: 1),
                     cell(40.6783, -73.9681, daysAgo: 3),
                     cell(40.6784, -73.9682, daysAgo: 40)]
        let brooklyn = PreviewGeography.progress(for: cells).first { $0.id == "brooklyn" }!
        XCTAssertEqual(brooklyn.hexagons, 3)
        XCTAssertEqual(brooklyn.hexagonsThisWeek, 2)
    }

    func testBoroughContainingIsNilOutsideTheCity() {
        // Prospect Heights.
        XCTAssertEqual(PreviewGeography.borough(
            containing: GeoCoordinate(latitude: 40.6770, longitude: -73.9680))?.id,
                       PreviewGeography.brooklyn.id)
        // Philadelphia.
        XCTAssertNil(PreviewGeography.borough(
            containing: GeoCoordinate(latitude: 39.9526, longitude: -75.1652)))
        // Yonkers, just north of the city.
        XCTAssertNil(PreviewGeography.borough(
            containing: GeoCoordinate(latitude: 40.9800, longitude: -73.8600)))
    }

    func testEveryBoroughCentreIsInsideItself() {
        for borough in PreviewGeography.boroughs {
            XCTAssertEqual(PreviewGeography.borough(containing: borough.centre)?.id, borough.id,
                           "\(borough.name) did not contain its own centre")
        }
    }
}
#endif

#if DEBUG
final class CompassTests: XCTestCase {
    func testCompassPointsRoundToTheNearestOfEight() {
        XCTAssertEqual(PreviewGeography.compassPoint(0), "north")
        XCTAssertEqual(PreviewGeography.compassPoint(359), "north")
        XCTAssertEqual(PreviewGeography.compassPoint(-90), "west")
        XCTAssertEqual(PreviewGeography.compassPoint(315), "north-west")
        XCTAssertEqual(PreviewGeography.compassPoint(100), "east")
        XCTAssertEqual(PreviewGeography.compassPoint(190), "south")
    }

    func testTheNearestUnvisitedNeighborhoodReportsHowFarAndWhichWay() {
        let cell = H3.cell(at: GeoCoordinate(latitude: 40.6782, longitude: -73.9680))!
        let visited = [PreviewGeography.VisitedCell(cell: cell, firstVisited: Date())]
        let brooklyn = PreviewGeography.progress(for: visited).first { $0.id == "brooklyn" }!
        let distance = try! XCTUnwrap(brooklyn.nearestUnvisitedDistance)
        // Prospect Heights to Park Slope is well under two kilometres.
        XCTAssertGreaterThan(distance, 200)
        XCTAssertLessThan(distance, 2_000)
        XCTAssertEqual(PreviewGeography.compassPoint(try! XCTUnwrap(brooklyn.nearestUnvisitedBearing)), "south-west")
    }
}
#endif

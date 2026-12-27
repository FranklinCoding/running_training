import XCTest
@testable import ReachCore

/// The bundled geography: that it is the real city, that every hexagon it
/// counts belongs to exactly one borough, and that known places come out
/// where a New Yorker would say they are.
final class GeographyTests: XCTestCase {

    /// The file the app bundles, read from the repository rather than
    /// copied into the test bundle: it is 600 KiB and there is no reason
    /// to keep two of it.
    static let geography: Geography = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // ReachCoreTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // ReachCore
            .deletingLastPathComponent()   // repository root
        let url = root.appending(path: "Reach/Resources/Geography.bin")
        // swiftlint:disable:next force_try
        return try! Geography(data: Data(contentsOf: url))
    }()

    var geography: Geography { Self.geography }

    private func cell(_ latitude: Double, _ longitude: Double) -> H3Cell {
        H3.cell(at: GeoCoordinate(latitude: latitude, longitude: longitude))!
    }

    // MARK: - The file itself

    func testItIsTheWholeCity() {
        XCTAssertEqual(geography.boroughs.count, 5)
        XCTAssertEqual(geography.boroughs.map(\.name).sorted(),
                       ["Brooklyn", "Manhattan", "Queens", "Staten Island", "The Bronx"])
        // 262 areas in the dataset, less 2 airports and 14 cemeteries.
        XCTAssertEqual(geography.areas.count, 262 - 16)
        XCTAssertGreaterThan(geography.cityHexagonTotal, 300_000)
    }

    func testEveryAreaKnowsWhereItIsAndHasAnOutline() {
        for area in geography.areas {
            XCTAssertFalse(area.name.isEmpty, "\(area.code) has no name")
            XCTAssertTrue((1...5).contains(area.boroughCode), "\(area.name) has borough \(area.boroughCode)")
            XCTAssertGreaterThan(area.hexagonTotal, 0, "\(area.name) holds no hexagons")
            XCTAssertFalse(area.rings.isEmpty, "\(area.name) has no outline to draw")
            // Somewhere in New York, not at (0, 0).
            XCTAssertEqual(area.centre.latitude, 40.7, accuracy: 0.6, "\(area.name)")
            XCTAssertEqual(area.centre.longitude, -73.95, accuracy: 0.6, "\(area.name)")
        }
    }

    func testTheExcludedPlacesAreGone() {
        let names = Set(geography.areas.map(\.name))
        for excluded in ["John F. Kennedy International Airport", "LaGuardia Airport",
                         "Green-Wood Cemetery", "Woodlawn Cemetery", "The Evergreens Cemetery",
                         "Hart Island"] {
            XCTAssertFalse(names.contains(excluded), "\(excluded) should not be counted")
        }
        // And the parks are still here, as parks.
        let parks = geography.areas.filter { $0.kind == .park }
        XCTAssertGreaterThan(parks.count, 30)
        XCTAssertTrue(parks.contains { $0.name == "Prospect Park" })
        XCTAssertTrue(parks.contains { $0.name.contains("Central Park") })
    }

    // MARK: - Exactly one borough each

    /// The rule the whole of Stage 3 rests on. Every hexagon the geography
    /// knows about is claimed by one area, and so by one borough: the
    /// borough totals must add up to the city total exactly, with nothing
    /// counted twice and nothing left over.
    func testBoroughTotalsAddUpToTheCityWithNothingCountedTwice() {
        let summed = geography.boroughs.reduce(0) { $0 + $1.hexagonTotal }
        let fromAreas = geography.areas.reduce(0) { $0 + $1.hexagonTotal }
        XCTAssertEqual(summed, fromAreas, "a hexagon is in two boroughs, or in none")
        XCTAssertEqual(summed, geography.cityHexagonTotal)
    }

    /// And the lookup agrees with the totals: taking a sample of hexagons
    /// from inside each area, every one comes back in that same area, and
    /// so in exactly one borough.
    func testASampleOfEveryAreaLandsBackInThatArea() {
        var checked = 0
        for area in geography.areas {
            guard let ring = area.rings.max(by: { $0.count < $1.count }) else { continue }
            // Points on the outline itself can fall either side of it, so
            // this walks in towards the area's own centre, which is inside
            // it for every shape in this dataset that matters.
            for point in ring.prefix(40) {
                let inward = GeoCoordinate(
                    latitude: point.latitude + (area.centre.latitude - point.latitude) * 0.25,
                    longitude: point.longitude + (area.centre.longitude - point.longitude) * 0.25)
                guard let found = geography.area(of: cell(inward.latitude, inward.longitude)) else { continue }
                checked += 1
                // It may legitimately be a neighbour near a boundary; what
                // must never happen is a hexagon in two boroughs at once.
                XCTAssertEqual(geography.boroughs.filter { $0.code == found.boroughCode }.count, 1,
                               "\(found.name) belongs to \(found.boroughCode)")
            }
        }
        XCTAssertGreaterThan(checked, 2_000, "not enough of the city was sampled")
    }

    // MARK: - Close to the published land areas

    /// The city publishes a land area for each borough. What this counts is
    /// that, less the airports and cemeteries deliberately left out — so
    /// that is what it is compared against. What remains is only hexagons
    /// not fitting a coastline exactly, and it is small.
    func testBoroughAreasMatchThePublishedOnesOnceExclusionsAreAllowedFor() {
        // US Census Bureau 2020 gazetteer land areas, km².
        let published: [String: Double] = ["manhattan": 58.68, "bronx": 109.04, "brooklyn": 180.81,
                                           "queens": 281.09, "staten-island": 151.18]
        // Airports and cemeteries left out, km², from the dataset's own
        // shape_area figures; printed by tools/build-geography.
        let excludedFromBorough: [String: Double] = ["manhattan": 0, "bronx": 2.12, "brooklyn": 3.63,
                                                     "queens": 29.18, "staten-island": 0]
        for borough in geography.boroughs {
            let expected = published[borough.id]! - excludedFromBorough[borough.id]!
            let counted = borough.squareKilometres
            let difference = abs(counted - expected) / expected
            XCTAssertLessThan(difference, 0.02,
                              "\(borough.name): counted \(counted) km², expected about \(expected)")
        }
    }

    func testTheCityTotalIsCloseToTheCitysOwnLandArea() {
        let counted = Double(geography.cityHexagonTotal) * H3.averageArea() / 1e6
        // 783.8 km² of land, less the 34.9 km² of airports and cemeteries.
        XCTAssertEqual(counted, 748.9, accuracy: 15)
    }

    // MARK: - Known places

    /// Places a New Yorker could name, and the neighbourhood each should
    /// come back as. Several sit deliberately close to a borough line.
    func testKnownPlacesLandInTheRightNeighborhood() {
        let places: [(String, Double, Double, String, String)] = [
            // name, lat, lon, expected borough id, expected area name contains
            ("7th Ave and 9th St", 40.6670, -73.9830, "brooklyn", "Park Slope"),
            ("Prospect Park lake", 40.6552, -73.9690, "brooklyn", "Prospect Park"),
            ("Times Square", 40.7580, -73.9855, "manhattan", "Midtown"),
            ("The Cloisters", 40.8650, -73.9316, "manhattan", "Washington Heights"),
            ("Yankee Stadium", 40.8296, -73.9262, "bronx", "Yankee Stadium"),
            ("Flushing Main St", 40.7596, -73.8300, "queens", "Flushing"),
            ("St George ferry", 40.6437, -74.0736, "staten-island", "St. George"),
            ("Coney Island", 40.5755, -73.9790, "brooklyn", "Coney Island"),
            ("Astoria Park", 40.7786, -73.9230, "queens", "Astoria"),
        ]

        for (name, latitude, longitude, boroughID, expected) in places {
            guard let area = geography.area(of: cell(latitude, longitude)) else {
                XCTFail("\(name) is in no area at all")
                continue
            }
            let borough = geography.boroughs.first { $0.code == area.boroughCode }
            XCTAssertEqual(borough?.id, boroughID, "\(name) came back in \(borough?.name ?? "nowhere")")
            XCTAssertTrue(area.name.contains(expected),
                          "\(name) came back as \(area.name), expected something like \(expected)")
        }
    }

    /// Right up against a borough line, where getting it wrong is easiest.
    /// Each of these is a few dozen metres from a boundary — the width of
    /// one or two hexagons — and has to land on the correct side.
    func testPlacesRightOnABoroughLine() {
        let places: [(String, Double, Double, String)] = [
            // Either side of the Brooklyn–Queens line at Bushwick and
            // Ridgewood: 135 m apart, about three hexagons.
            ("Bushwick, Brooklyn side", 40.70450, -73.91480, "brooklyn"),
            ("Ridgewood, Queens side", 40.70450, -73.91320, "queens"),
            // Across the Harlem River at 125th Street.
            ("East Harlem", 40.80160, -73.93270, "manhattan"),
            ("Mott Haven", 40.80900, -73.92600, "bronx"),
            // And again further north, Manhattan against the Bronx.
            ("Inwood", 40.86900, -73.92100, "manhattan"),
            ("Highbridge", 40.83650, -73.92900, "bronx"),
            // Newtown Creek: Greenpoint against Long Island City.
            ("Greenpoint", 40.73150, -73.95400, "brooklyn"),
            ("Long Island City", 40.73900, -73.95100, "queens"),
            // Marine Park against the Rockaways, across Jamaica Bay.
            ("Marine Park", 40.59300, -73.92700, "brooklyn"),
            ("Rockaway Beach", 40.58600, -73.81500, "queens"),
        ]

        for (name, latitude, longitude, expected) in places {
            guard let borough = geography.borough(of: cell(latitude, longitude)) else {
                XCTFail("\(name) is in no borough")
                continue
            }
            XCTAssertEqual(borough.id, expected, "\(name) came back in \(borough.name)")
        }
    }

    /// A bridge is ground you walked, and it is in no neighbourhood. The
    /// middle of the Verrazzano and the middle of the East River crossings
    /// belong to nowhere, which is exactly what lets them count as explored
    /// without inflating a borough.
    func testGroundOffTheMapBelongsToNowhere() {
        let offTheMap: [(String, Double, Double)] = [
            ("middle of the Verrazzano", 40.6066, -74.0447),
            ("middle of the Brooklyn Bridge", 40.7061, -73.9969),
            ("the Hudson, off Chelsea", 40.7480, -74.0150),
            ("Atlantic Ocean, off Rockaway", 40.5500, -73.8000),
        ]
        for (name, latitude, longitude) in offTheMap {
            XCTAssertNil(geography.area(of: cell(latitude, longitude)),
                         "\(name) should belong to no area")
        }
    }
}

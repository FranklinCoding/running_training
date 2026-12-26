import XCTest
@testable import ReachCore

final class UnitsTests: XCTestCase {
    private let us = Locale(identifier: "en_US")
    private let fr = Locale(identifier: "fr_FR")
    private let gb = Locale(identifier: "en_GB")

    func testSystemFollowsTheRegion() {
        XCTAssertEqual(Units.system(for: us), .imperial)
        XCTAssertEqual(Units.system(for: gb), .imperial)
        XCTAssertEqual(Units.system(for: fr), .metric)
    }

    func testAreaInSquareMiles() {
        let (value, symbol) = Units.area(squareMetres: 12_760_000, locale: us)
        XCTAssertEqual(symbol, "MI²")
        XCTAssertEqual(value, 4.927, accuracy: 0.001)
    }

    func testAreaInSquareKilometres() {
        let (value, symbol) = Units.area(squareMetres: 12_760_000, locale: fr)
        XCTAssertEqual(symbol, "KM²")
        XCTAssertEqual(value, 12.76, accuracy: 0.001)
    }

    func testLongDistances() {
        let (miles, mileSymbol) = Units.distance(metres: 3000, locale: us)
        XCTAssertEqual(mileSymbol, "MI")
        XCTAssertEqual(miles, 1.864, accuracy: 0.001)

        let (km, kmSymbol) = Units.distance(metres: 3000, locale: fr)
        XCTAssertEqual(kmSymbol, "KM")
        XCTAssertEqual(km, 3, accuracy: 0.001)
    }

    func testShortDistancesDropToFeetAndMetres() {
        let (feet, footSymbol) = Units.distance(metres: 120, locale: us)
        XCTAssertEqual(footSymbol, "FT")
        XCTAssertEqual(feet, 394, accuracy: 1)
        XCTAssertTrue(Units.isWholeNumber(symbol: footSymbol))

        let (metres, metreSymbol) = Units.distance(metres: 120, locale: fr)
        XCTAssertEqual(metreSymbol, "M")
        XCTAssertEqual(metres, 120, accuracy: 0.001)
    }

    func testAreaNeverLosesPrecisionToRounding() {
        // A single hexagon is about 2,150 m². It must not print as zero.
        let (value, _) = Units.area(squareMetres: 2150, locale: us)
        XCTAssertGreaterThan(value, 0.0008)
    }
}

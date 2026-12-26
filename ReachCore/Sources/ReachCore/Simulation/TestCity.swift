// Test-data generation. Debug builds only: App Review guideline 2.3.1 forbids
// hidden features, so none of this may exist in a Release binary. `swift test`
// builds in debug, so the tests still see it.
#if DEBUG
import Foundation

/// Rough anchor points used to generate test data, with the direction the
/// local street grid runs.
///
/// These are coarse, public landmarks picked by hand. They are not a
/// geographic dataset and nothing outside test-data generation should read
/// them: the real borough and neighborhood boundaries arrive with the NYC
/// Open Data work, and will replace the `borough` label here.
public enum TestCity {
    public struct Area: Sendable, Hashable {
        public let name: String
        /// Plain label for now. Stage 3 replaces this with real boundaries.
        public let borough: String
        public let centre: GeoCoordinate
        /// Degrees from north that the long axis of the grid runs along.
        public let gridBearing: Double
        /// Metres between cross streets along that axis.
        public let blockLength: Double

        public init(name: String, borough: String, centre: GeoCoordinate,
                    gridBearing: Double, blockLength: Double = 80) {
            self.name = name
            self.borough = borough
            self.centre = centre
            self.gridBearing = gridBearing
            self.blockLength = blockLength
        }
    }

    public static let manhattan = Area(name: "Midtown", borough: "Manhattan",
                                       centre: GeoCoordinate(latitude: 40.7549, longitude: -73.9840),
                                       gridBearing: 29, blockLength: 80)
    public static let lowerManhattan = Area(name: "East Village", borough: "Manhattan",
                                            centre: GeoCoordinate(latitude: 40.7265, longitude: -73.9815),
                                            gridBearing: 29, blockLength: 80)
    public static let brooklyn = Area(name: "Prospect Heights", borough: "Brooklyn",
                                      centre: GeoCoordinate(latitude: 40.6782, longitude: -73.9680),
                                      gridBearing: 58, blockLength: 80)
    public static let southBrooklyn = Area(name: "Sunset Park", borough: "Brooklyn",
                                           centre: GeoCoordinate(latitude: 40.6453, longitude: -74.0120),
                                           gridBearing: 58, blockLength: 80)
    public static let queens = Area(name: "Astoria", borough: "Queens",
                                    centre: GeoCoordinate(latitude: 40.7644, longitude: -73.9235),
                                    gridBearing: 15, blockLength: 90)
    public static let farQueens = Area(name: "Flushing", borough: "Queens",
                                       centre: GeoCoordinate(latitude: 40.7585, longitude: -73.8300),
                                       gridBearing: 0, blockLength: 95)
    public static let bronx = Area(name: "Fordham", borough: "The Bronx",
                                   centre: GeoCoordinate(latitude: 40.8610, longitude: -73.8900),
                                   gridBearing: 10, blockLength: 90)
    public static let statenIsland = Area(name: "St. George", borough: "Staten Island",
                                          centre: GeoCoordinate(latitude: 40.6430, longitude: -74.0760),
                                          gridBearing: 45, blockLength: 110)

    public static let all: [Area] = [manhattan, lowerManhattan, brooklyn, southBrooklyn,
                                     queens, farQueens, bronx, statenIsland]

    /// One area per borough, for presets that want to touch all five.
    public static let oneEach: [Area] = [manhattan, brooklyn, queens, bronx, statenIsland]
}

/// Builds street-shaped routes on a rotated grid.
///
/// Real street geometry is not bundled, so routes are generated: right-angle
/// turns on a block grid, which traces like a city walk rather than a
/// straight line across rooftops. Test data only, never shown as real.
public struct GridRouter: Sendable {
    public let area: TestCity.Area
    private var rng: SplitMix64

    public init(area: TestCity.Area, seed: UInt64) {
        self.area = area
        self.rng = SplitMix64(seed: seed)
    }

    /// A route roughly `metres` long, starting within `spread` metres of the
    /// area centre and turning every block or two.
    public mutating func route(metres: Double, spread: Double = 900) -> [GeoCoordinate] {
        var point = Geo.destination(from: area.centre,
                                    metres: rng.nextDouble(in: 0...spread),
                                    bearing: rng.nextDouble(in: 0...360))
        var path = [point]
        var travelled = 0.0
        // Start along one of the two grid axes.
        var alongAvenue = rng.next() % 2 == 0
        var sign: Double = rng.next() % 2 == 0 ? 1 : -1

        while travelled < metres {
            let legBlocks = rng.nextInt(in: 1...3)
            let legLength = area.blockLength * Double(legBlocks) * (alongAvenue ? 3.2 : 1.0)
            let bearing = area.gridBearing + (alongAvenue ? 0 : 90) + (sign > 0 ? 0 : 180)
            point = Geo.destination(from: point, metres: legLength, bearing: bearing)
            path.append(point)
            travelled += legLength

            alongAvenue.toggle()
            // Mostly carry on in the same direction; occasionally double back.
            if rng.nextInt(in: 0...3) == 0 { sign *= -1 }
        }
        return path
    }

    /// An out-and-back route that returns to where it started, like an errand.
    public mutating func loop(metres: Double, spread: Double = 900) -> [GeoCoordinate] {
        let out = route(metres: metres / 2, spread: spread)
        return out + out.dropLast().reversed()
    }

    /// A short route that is guaranteed to pass through `anchor`, used for
    /// rules about returning to the same place.
    public mutating func pass(through anchor: GeoCoordinate, metres: Double = 120) -> [GeoCoordinate] {
        let bearing = area.gridBearing + (rng.next() % 2 == 0 ? 0 : 90)
        return [Geo.destination(from: anchor, metres: metres / 2, bearing: bearing + 180),
                anchor,
                Geo.destination(from: anchor, metres: metres / 2, bearing: bearing)]
    }
}
#endif

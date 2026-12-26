// Provisional geography, for designing against test data. Debug builds only.
//
// Stage 3 of the brief replaces every line of this with NYC Open Data's 2020
// Neighborhood Tabulation Areas: real borough outlines, real neighborhood
// boundaries, real hexagon totals with water, airports and cemeteries taken
// out. Until then the borough page needs *some* numbers to be laid out
// against, and inventing them would be worse than deriving them, so:
//
// - Borough land areas below are the published figures. The hexagon total for
//   a borough is that area divided by the average area of one H3 cell at the
//   coverage resolution. It ignores the exclusions, so it runs a little high.
// - A neighborhood here is a point and a radius, not a boundary. A cell counts
//   towards a neighborhood when it falls inside that circle, so its percentage
//   can never exceed 100 and the arithmetic stays honest, but the shapes are
//   wrong and the names are approximate.
// - Centres are coarse, hand-picked public landmarks, like `TestCity`.
//
// Nothing outside test-data generation and the design preview may read this.
#if DEBUG
import Foundation

public enum PreviewGeography {
    // MARK: Boroughs

    public struct Borough: Identifiable, Sendable, Hashable {
        public let id: String
        public let name: String
        /// For tight spaces. Never a transit line bullet.
        public let abbreviation: String
        /// Published land area, square kilometres.
        public let landAreaSquareKilometres: Double
        public let centre: GeoCoordinate

        /// Provisional: land area divided by one cell's average area.
        public var hexagonTotal: Int {
            Int((landAreaSquareKilometres * 1_000_000 / H3.averageArea()).rounded())
        }
    }

    public static let manhattan = Borough(id: "manhattan", name: "Manhattan", abbreviation: "MN",
                                          landAreaSquareKilometres: 59.1,
                                          centre: GeoCoordinate(latitude: 40.7831, longitude: -73.9712))
    public static let brooklyn = Borough(id: "brooklyn", name: "Brooklyn", abbreviation: "BK",
                                         landAreaSquareKilometres: 179.7,
                                         centre: GeoCoordinate(latitude: 40.6500, longitude: -73.9500))
    public static let queens = Borough(id: "queens", name: "Queens", abbreviation: "QN",
                                       landAreaSquareKilometres: 281.1,
                                       centre: GeoCoordinate(latitude: 40.7200, longitude: -73.8000))
    public static let bronx = Borough(id: "bronx", name: "The Bronx", abbreviation: "BX",
                                      landAreaSquareKilometres: 109.2,
                                      centre: GeoCoordinate(latitude: 40.8500, longitude: -73.8700))
    public static let statenIsland = Borough(id: "staten-island", name: "Staten Island", abbreviation: "SI",
                                             landAreaSquareKilometres: 151.2,
                                             centre: GeoCoordinate(latitude: 40.5800, longitude: -74.1500))

    /// In the order New Yorkers say them.
    public static let boroughs: [Borough] = [manhattan, brooklyn, queens, bronx, statenIsland]

    public static func borough(_ id: String) -> Borough? {
        boroughs.first { $0.id == id }
    }

    // MARK: Neighborhoods

    public struct Neighborhood: Identifiable, Sendable, Hashable {
        public let id: String
        public let name: String
        public let boroughID: String
        public let centre: GeoCoordinate
        /// Provisional stand-in for a boundary.
        public let radiusMetres: Double

        public init(_ name: String, _ boroughID: String, _ latitude: Double, _ longitude: Double,
                    radiusMetres: Double = 1_100) {
            self.id = boroughID + "/" + name.lowercased().replacingOccurrences(of: " ", with: "-")
            self.name = name
            self.boroughID = boroughID
            self.centre = GeoCoordinate(latitude: latitude, longitude: longitude)
            self.radiusMetres = radiusMetres
        }

        public var areaSquareKilometres: Double {
            .pi * radiusMetres * radiusMetres / 1_000_000
        }

        public var hexagonTotal: Int {
            Int((.pi * radiusMetres * radiusMetres / H3.averageArea()).rounded())
        }
    }

    public static let neighborhoods: [Neighborhood] = [
        // Manhattan
        Neighborhood("Midtown", "manhattan", 40.7549, -73.9840),
        Neighborhood("Chelsea", "manhattan", 40.7465, -74.0014),
        Neighborhood("East Village", "manhattan", 40.7265, -73.9815),
        Neighborhood("Lower East Side", "manhattan", 40.7150, -73.9843),
        Neighborhood("Financial District", "manhattan", 40.7075, -74.0113),
        Neighborhood("Upper West Side", "manhattan", 40.7870, -73.9754),
        Neighborhood("Upper East Side", "manhattan", 40.7736, -73.9566),
        Neighborhood("Harlem", "manhattan", 40.8116, -73.9465),
        Neighborhood("Washington Heights", "manhattan", 40.8417, -73.9393),
        Neighborhood("Inwood", "manhattan", 40.8677, -73.9212),
        // Brooklyn
        Neighborhood("Prospect Heights", "brooklyn", 40.6782, -73.9680),
        Neighborhood("Park Slope", "brooklyn", 40.6681, -73.9806),
        Neighborhood("Sunset Park", "brooklyn", 40.6453, -74.0120),
        Neighborhood("Williamsburg", "brooklyn", 40.7081, -73.9571),
        Neighborhood("Bushwick", "brooklyn", 40.6944, -73.9213),
        Neighborhood("Bedford-Stuyvesant", "brooklyn", 40.6872, -73.9418),
        Neighborhood("Brooklyn Heights", "brooklyn", 40.6959, -73.9936),
        Neighborhood("Flatbush", "brooklyn", 40.6409, -73.9624),
        Neighborhood("Bay Ridge", "brooklyn", 40.6264, -74.0299),
        Neighborhood("Canarsie", "brooklyn", 40.6400, -73.9020),
        Neighborhood("Coney Island", "brooklyn", 40.5755, -73.9707),
        // Queens
        Neighborhood("Astoria", "queens", 40.7644, -73.9235),
        Neighborhood("Long Island City", "queens", 40.7447, -73.9485),
        Neighborhood("Jackson Heights", "queens", 40.7557, -73.8831),
        Neighborhood("Flushing", "queens", 40.7585, -73.8300),
        Neighborhood("Ridgewood", "queens", 40.7040, -73.9010),
        Neighborhood("Forest Hills", "queens", 40.7196, -73.8448),
        Neighborhood("Jamaica", "queens", 40.7020, -73.7890),
        Neighborhood("Rockaway Beach", "queens", 40.5860, -73.8120),
        // The Bronx
        Neighborhood("Mott Haven", "bronx", 40.8090, -73.9229),
        Neighborhood("Hunts Point", "bronx", 40.8120, -73.8840),
        Neighborhood("Fordham", "bronx", 40.8610, -73.8900),
        Neighborhood("Riverdale", "bronx", 40.8900, -73.9120),
        Neighborhood("Throgs Neck", "bronx", 40.8180, -73.8200),
        Neighborhood("Pelham Bay", "bronx", 40.8500, -73.8330),
        // Staten Island
        Neighborhood("St. George", "staten-island", 40.6430, -74.0760),
        Neighborhood("Port Richmond", "staten-island", 40.6350, -74.1270),
        Neighborhood("New Dorp", "staten-island", 40.5730, -74.1170),
        Neighborhood("Great Kills", "staten-island", 40.5540, -74.1510),
        Neighborhood("Tottenville", "staten-island", 40.5120, -74.2460),
    ]

    public static func neighborhoods(in boroughID: String) -> [Neighborhood] {
        neighborhoods.filter { $0.boroughID == boroughID }
    }

    // MARK: Working out where a cell is

    /// The neighborhood a coordinate falls in, if any circle covers it. When
    /// circles overlap the nearest centre wins.
    public static func neighborhood(at coordinate: GeoCoordinate) -> Neighborhood? {
        var best: (Neighborhood, Double)?
        for area in neighborhoods {
            let distance = Geo.distance(coordinate, area.centre)
            guard distance <= area.radiusMetres else { continue }
            if best == nil || distance < best!.1 { best = (area, distance) }
        }
        return best?.0
    }

    /// Which borough a coordinate belongs to. Inside a neighborhood circle the
    /// answer is that neighborhood's borough; outside, the nearest borough
    /// centre, which is crude near the water and good enough for test data.
    /// The borough you are standing in, or nil if you are not in the city.
    ///
    /// Provisional, like everything else here: a point counts as inside when
    /// it is within 12 km of a borough's centre, which covers all five and
    /// keeps out New Jersey, Westchester and anyone on holiday. Stage 3
    /// replaces it with the real boundaries.
    public static func borough(containing coordinate: GeoCoordinate) -> Borough? {
        let nearest = boroughs.min { Geo.distance(coordinate, $0.centre) < Geo.distance(coordinate, $1.centre) }
        guard let nearest, Geo.distance(coordinate, nearest.centre) <= 12_000 else { return nil }
        return nearest
    }

    public static func borough(at coordinate: GeoCoordinate) -> Borough {
        if let area = neighborhood(at: coordinate), let found = borough(area.boroughID) {
            return found
        }
        return boroughs.min { Geo.distance(coordinate, $0.centre) < Geo.distance(coordinate, $1.centre) }!
    }

    // MARK: Progress

    /// One explored cell, with the day it was first reached.
    public struct VisitedCell: Sendable, Hashable {
        public let cell: H3Cell
        public let firstVisited: Date

        public init(cell: H3Cell, firstVisited: Date) {
            self.cell = cell
            self.firstVisited = firstVisited
        }
    }

    public struct NeighborhoodProgress: Identifiable, Sendable, Hashable {
        public let neighborhood: Neighborhood
        public let hexagons: Int
        public var id: String { neighborhood.id }
        public var name: String { neighborhood.name }
        /// 0...1 of this neighborhood's provisional total.
        public var fraction: Double {
            guard neighborhood.hexagonTotal > 0 else { return 0 }
            return min(1, Double(hexagons) / Double(neighborhood.hexagonTotal))
        }
    }

    public struct BoroughProgress: Identifiable, Sendable, Hashable {
        public let borough: Borough
        public let hexagons: Int
        /// Every neighborhood in the borough, most explored first.
        public let neighborhoods: [NeighborhoodProgress]
        /// The closest one with nothing in it yet, measured from where you
        /// have been in this borough.
        public let nearestUnvisited: Neighborhood?
        /// How far away that is, in metres, and which way.
        public let nearestUnvisitedDistance: Double?
        public let nearestUnvisitedBearing: Double?
        /// How many of these cells you first reached in the last seven days.
        public let hexagonsThisWeek: Int

        public var id: String { borough.id }
        public var name: String { borough.name }
        public var fraction: Double {
            guard borough.hexagonTotal > 0 else { return 0 }
            return min(1, Double(hexagons) / Double(borough.hexagonTotal))
        }
        public var squareKilometres: Double {
            Double(hexagons) * H3.averageArea() / 1_000_000
        }
    }

    /// Splits explored cells across the five boroughs.
    public static func progress(for cells: [VisitedCell], asOf now: Date = Date()) -> [BoroughProgress] {
        var perBorough: [String: Int] = [:]
        var perNeighborhood: [String: Int] = [:]
        var recentPerBorough: [String: Int] = [:]
        var pointsPerBorough: [String: [GeoCoordinate]] = [:]
        let weekAgo = now.addingTimeInterval(-7 * 24 * 3600)

        for visited in cells {
            guard let centre = H3.center(of: visited.cell) else { continue }
            let area = neighborhood(at: centre)
            let boroughID = area?.boroughID ?? borough(at: centre).id
            perBorough[boroughID, default: 0] += 1
            if let area { perNeighborhood[area.id, default: 0] += 1 }
            if visited.firstVisited >= weekAgo { recentPerBorough[boroughID, default: 0] += 1 }
            pointsPerBorough[boroughID, default: []].append(centre)
        }

        return boroughs.map { borough in
            let ranked = neighborhoods(in: borough.id)
                .map { NeighborhoodProgress(neighborhood: $0, hexagons: perNeighborhood[$0.id] ?? 0) }
                .sorted { $0.hexagons != $1.hexagons ? $0.hexagons > $1.hexagons : $0.name < $1.name }

            // Measured from the middle of where you have actually been in this
            // borough, so the suggestion is next door rather than across it.
            let visitedPoints = pointsPerBorough[borough.id] ?? []
            let from = visitedPoints.isEmpty ? borough.centre : centroid(of: visitedPoints)
            let nearest = ranked.filter { $0.hexagons == 0 }
                .min { Geo.distance(from, $0.neighborhood.centre) < Geo.distance(from, $1.neighborhood.centre) }

            return BoroughProgress(borough: borough,
                                   hexagons: perBorough[borough.id] ?? 0,
                                   neighborhoods: ranked,
                                   nearestUnvisited: nearest?.neighborhood,
                                   nearestUnvisitedDistance: nearest.map { Geo.distance(from, $0.neighborhood.centre) },
                                   nearestUnvisitedBearing: nearest.map { Geo.bearing(from: from, to: $0.neighborhood.centre) },
                                   hexagonsThisWeek: recentPerBorough[borough.id] ?? 0)
        }
    }

    /// "north-west" and so on, for copy that tells you which way to walk.
    public static func compassPoint(_ bearing: Double) -> String {
        let names = ["north", "north-east", "east", "south-east",
                     "south", "south-west", "west", "north-west"]
        let index = Int(((bearing.truncatingRemainder(dividingBy: 360) + 360)
            .truncatingRemainder(dividingBy: 360) / 45).rounded()) % 8
        return names[index]
    }

    static func centroid(of points: [GeoCoordinate]) -> GeoCoordinate {
        guard !points.isEmpty else { return GeoCoordinate(latitude: 0, longitude: 0) }
        let count = Double(points.count)
        return GeoCoordinate(latitude: points.reduce(0) { $0 + $1.latitude } / count,
                             longitude: points.reduce(0) { $0 + $1.longitude } / count)
    }
}
#endif

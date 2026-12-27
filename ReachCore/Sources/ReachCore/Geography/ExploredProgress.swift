import Foundation

/// How much of each borough and each neighbourhood you have walked, counted
/// from the stored hexagons against the city's own boundaries.
///
/// Three rules hold everywhere in here, and the tests hold them to it:
///
/// 1. **Every counted hexagon belongs to exactly one borough**, because the
///    areas are a partition of the city's land and a hexagon is placed by
///    where its centre falls.
/// 2. **Ground that belongs to no area still counts as explored.** A bridge
///    over the East River is somewhere you went. It is in your total and in
///    your square mileage; it is in no borough's numerator, so it cannot
///    push a percentage up.
/// 3. **Nothing goes over 100%.** It cannot by construction — what is
///    counted is a subset of what was totalled — and it is clamped anyway,
///    because a number over 100% in an app about exploring a city would be
///    the most obviously wrong thing on the screen.
public struct ExploredProgress: Sendable {

    public struct VisitedCell: Sendable, Hashable {
        public let cell: H3Cell
        public let firstVisited: Date

        public init(cell: H3Cell, firstVisited: Date) {
            self.cell = cell
            self.firstVisited = firstVisited
        }
    }

    public struct AreaProgress: Identifiable, Sendable, Hashable {
        public let area: Geography.Area
        public let hexagons: Int
        /// How many of these you first reached on the most recent day you
        /// reached any new ground at all.
        public let hexagonsOnLastWalk: Int

        public var id: String { area.code }
        public var name: String { area.name }
        public var kind: Geography.AreaKind { area.kind }
        public var fraction: Double {
            guard area.hexagonTotal > 0 else { return 0 }
            return min(1, Double(hexagons) / Double(area.hexagonTotal))
        }
    }

    public struct BoroughProgress: Identifiable, Sendable, Hashable {
        public let borough: Geography.Borough
        public let hexagons: Int
        /// Neighbourhoods and the handful of named places that are neither
        /// park nor neighbourhood, most explored first.
        public let neighborhoods: [AreaProgress]
        /// Parks, listed on their own so a park never reads as somewhere
        /// people live.
        public let parks: [AreaProgress]
        /// The closest neighbourhood with nothing in it yet, measured from
        /// the middle of where you have been in this borough.
        public let nearestUnvisited: Geography.Area?
        public let nearestUnvisitedDistance: Double?
        public let nearestUnvisitedBearing: Double?
        /// New ground on the most recent day you reached any.
        public let hexagonsOnLastWalk: Int
        /// New ground in the last seven days.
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
        /// Every named place in the borough, ranked, parks included.
        public var everywhere: [AreaProgress] {
            (neighborhoods + parks).sorted {
                $0.hexagons != $1.hexagons ? $0.hexagons > $1.hexagons : $0.name < $1.name
            }
        }
    }

    public let boroughs: [BoroughProgress]
    /// Hexagons reached that are inside no area: bridges, piers, slivers the
    /// coastline cut off. Explored, counted in your total, in no percentage.
    public let hexagonsOutsideEveryArea: Int
    /// Everything reached, wherever it was.
    public let hexagons: Int
    /// The most recent day any new ground was reached, and how much.
    public let lastWalkDay: Date?
    public let hexagonsOnLastWalk: Int

    public var cityHexagonTotal: Int
    public var cityFraction: Double {
        guard cityHexagonTotal > 0 else { return 0 }
        // Only ground inside a borough counts towards the city, so walking
        // every bridge in New York cannot take this past 100%.
        let inside = hexagons - hexagonsOutsideEveryArea
        return min(1, Double(inside) / Double(cityHexagonTotal))
    }

    // MARK: - Working it out

    public init(cells: [VisitedCell],
                geography: Geography,
                calendar: Calendar = .autoupdatingCurrent,
                asOf now: Date = Date()) {
        cityHexagonTotal = geography.cityHexagonTotal
        hexagons = cells.count

        // The last walk is the most recent day new ground was reached, not
        // "today": somebody opening the app on Tuesday should still see what
        // Sunday's walk added rather than a row of zeroes.
        let lastDay = cells.map { calendar.startOfDay(for: $0.firstVisited) }.max()
        lastWalkDay = lastDay

        var perArea: [Int: Int] = [:]
        var perAreaLastWalk: [Int: Int] = [:]
        var perBorough: [Int: Int] = [:]
        var perBoroughLastWalk: [Int: Int] = [:]
        var perBoroughThisWeek: [Int: Int] = [:]
        var pointsPerBorough: [Int: [GeoCoordinate]] = [:]
        var outside = 0
        var onLastWalk = 0
        let weekAgo = now.addingTimeInterval(-7 * 24 * 3_600)

        for visited in cells {
            let isLastWalk = lastDay.map { calendar.startOfDay(for: visited.firstVisited) == $0 } ?? false
            if isLastWalk { onLastWalk += 1 }

            guard let index = geography.areaIndex(of: visited.cell) else {
                outside += 1
                continue
            }
            let area = geography.areas[index]
            perArea[index, default: 0] += 1
            perBorough[area.boroughCode, default: 0] += 1
            if isLastWalk {
                perAreaLastWalk[index, default: 0] += 1
                perBoroughLastWalk[area.boroughCode, default: 0] += 1
            }
            if visited.firstVisited >= weekAgo { perBoroughThisWeek[area.boroughCode, default: 0] += 1 }
            if let centre = H3.center(of: visited.cell) {
                pointsPerBorough[area.boroughCode, default: []].append(centre)
            }
        }

        hexagonsOutsideEveryArea = outside
        hexagonsOnLastWalk = onLastWalk

        boroughs = geography.boroughs.map { borough in
            var ranked: [AreaProgress] = []
            for (index, area) in geography.areas.enumerated() where area.boroughCode == borough.code {
                ranked.append(AreaProgress(area: area,
                                           hexagons: perArea[index] ?? 0,
                                           hexagonsOnLastWalk: perAreaLastWalk[index] ?? 0))
            }
            ranked.sort { $0.hexagons != $1.hexagons ? $0.hexagons > $1.hexagons : $0.name < $1.name }

            // Measured from the middle of where you have actually been in
            // this borough, so what it suggests is next door rather than
            // across the borough.
            let visitedPoints = pointsPerBorough[borough.code] ?? []
            let from = visitedPoints.isEmpty
                ? Self.centroid(of: geography.areas.filter { $0.boroughCode == borough.code }.map(\.centre))
                : Self.centroid(of: visitedPoints)
            let nearest = ranked
                .filter { $0.hexagons == 0 && $0.kind == .neighborhood }
                .min { Geo.distance(from, $0.area.centre) < Geo.distance(from, $1.area.centre) }

            return BoroughProgress(
                borough: borough,
                hexagons: perBorough[borough.code] ?? 0,
                neighborhoods: ranked.filter { $0.kind != .park },
                parks: ranked.filter { $0.kind == .park },
                nearestUnvisited: nearest?.area,
                nearestUnvisitedDistance: nearest.map { Geo.distance(from, $0.area.centre) },
                nearestUnvisitedBearing: nearest.map { Geo.bearing(from: from, to: $0.area.centre) },
                hexagonsOnLastWalk: perBoroughLastWalk[borough.code] ?? 0,
                hexagonsThisWeek: perBoroughThisWeek[borough.code] ?? 0)
        }
    }

    public func borough(_ id: String) -> BoroughProgress? {
        boroughs.first { $0.id == id }
    }

    /// The borough you have walked most of, for opening the page on
    /// somewhere that means something to you.
    public var busiestBorough: BoroughProgress? {
        boroughs.filter { $0.hexagons > 0 }.max {
            $0.hexagons != $1.hexagons ? $0.hexagons < $1.hexagons : $0.name > $1.name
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

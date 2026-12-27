import Foundation

/// What share of each place the map shows as open.
///
/// Three rules, and the tests hold them to it.
///
/// 1. **The numbers are the map.** Both sides of every fraction are the
///    same five metre grid the map's own area figure is counted on:
///    streets opened at their width, blocks filled, soft ground. Nothing
///    is counted here that is not drawn, and nothing drawn is left out.
/// 2. **Divided by the same kind of thing.** The bottom of the fraction is
///    the ground this map would open if you walked every street and path
///    in the place — not its land, which nobody walks every square metre
///    of. So 100% is reachable and means "I have walked all of this".
/// 3. **Nothing goes over 100%.** Soft ground off the street network, and
///    squares that land just outside a boundary, are real ground and go in
///    the city's square mileage, but a place's share is clamped to what
///    there is to open there. A number over 100% in an app about walking a
///    city would be the most obviously wrong thing on the screen.
public struct MapProgress: Sendable, Equatable {

    public struct Place: Identifiable, Sendable, Hashable {
        public let code: String
        public let name: String
        public let kind: Geography.AreaKind
        /// Square metres of this place the map is showing as open.
        public let openedSquareMetres: Double
        /// Square metres there are to open here at all.
        public let openableSquareMetres: Double
        /// How much of it was opened on the most recent walk that opened
        /// anything new.
        public let openedOnLastWalk: Double

        public var id: String { code }
        public var fraction: Double {
            guard openableSquareMetres > 0 else { return 0 }
            return min(1, openedSquareMetres / openableSquareMetres)
        }
        /// Whether there is anything here to walk. A place that is all
        /// water or runway has no streets, and showing it at 0% for ever
        /// would be a reproach for something nobody can do.
        public var isWalkable: Bool { openableSquareMetres > 0 }
    }

    public struct Borough: Identifiable, Sendable, Hashable {
        public let borough: Geography.Borough
        public let openedSquareMetres: Double
        public let openableSquareMetres: Double
        public let openedOnLastWalk: Double
        /// What the last seven days added here.
        public let openedThisWeek: Double
        /// The nearest place in this borough with nothing open in it yet,
        /// measured from the middle of where you have actually been here.
        public let nearestUnvisited: Geography.Area?
        public let nearestUnvisitedDistance: Double?
        public let nearestUnvisitedBearing: Double?
        /// Neighbourhoods and the few named places that are neither park
        /// nor neighbourhood, most walked first.
        public let neighborhoods: [Place]
        /// Parks, on their own, so a park never reads as somewhere people
        /// live.
        public let parks: [Place]

        public var id: String { borough.id }
        public var name: String { borough.name }
        public var fraction: Double {
            guard openableSquareMetres > 0 else { return 0 }
            return min(1, openedSquareMetres / openableSquareMetres)
        }
        /// Its places as one list.
        public var everywhere: [Place] { neighborhoods + parks }
    }

    public let boroughs: [Borough]
    /// Every square metre the map shows as open, boundaries or no
    /// boundaries. A bridge over the East River is somewhere you went.
    public let openedSquareMetres: Double
    /// Everything there is to open in the whole city.
    public let openableSquareMetres: Double

    public var fraction: Double {
        guard openableSquareMetres > 0 else { return 0 }
        return min(1, cityOpenedSquareMetres / openableSquareMetres)
    }
    /// The part of what is open that lies inside the city's own places, so
    /// the city percentage is divided by the same kind of thing as the
    /// borough ones.
    public let cityOpenedSquareMetres: Double
    /// The day the first ground was opened.
    public let firstDay: Date?
    /// How many days opened ground that had never been opened before.
    public let daysWithNewGround: Int
    /// The day that opened the most, and how much it opened.
    public let bestDay: Day?

    public struct Day: Sendable, Hashable {
        public let date: Date
        public let squareMetres: Double
    }

    public init(boroughs: [Borough], openedSquareMetres: Double,
                cityOpenedSquareMetres: Double, openableSquareMetres: Double,
                firstDay: Date? = nil, daysWithNewGround: Int = 0,
                bestDay: Day? = nil) {
        self.boroughs = boroughs
        self.openedSquareMetres = openedSquareMetres
        self.cityOpenedSquareMetres = cityOpenedSquareMetres
        self.openableSquareMetres = openableSquareMetres
        self.firstDay = firstDay
        self.daysWithNewGround = daysWithNewGround
        self.bestDay = bestDay
    }

    /// Works the figures out from the squares the map has opened.
    ///
    /// `opened` is what the map draws, on the counting grid, with the day
    /// each square was first opened. Every square is placed by the cell it
    /// falls in, which is how a square finds its neighbourhood — the same
    /// placement the rest of the app uses, so a square cannot be in one
    /// place on the map and another in the figures.
    public static func measure(opened: [OpenedSquare], geography: Geography,
                               openable: OpenableGround) -> MapProgress {
        let squareMetres = ExploredNetwork.countingGrid * ExploredNetwork.countingGrid
        let lastDay = opened.map(\.firstOpened).max().map {
            Calendar.current.startOfDay(for: $0)
        }

        // Every figure on every screen comes from these same squares, so
        // a day's worth of walking and a borough's share are the same
        // measurement asked two ways and cannot disagree.
        var byDay: [Date: Double] = [:]
        for square in opened {
            byDay[Calendar.current.startOfDay(for: square.firstOpened), default: 0] += squareMetres
        }
        let best = byDay.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }

        let weekAgo = Date().addingTimeInterval(-7 * 24 * 3_600)
        var openedByCode: [String: Double] = [:]
        var lastWalkByCode: [String: Double] = [:]
        var thisWeekByCode: [String: Double] = [:]
        var pointsPerBorough: [Int: [GeoCoordinate]] = [:]
        for square in opened {
            guard let area = geography.area(of: square.cell) else { continue }
            openedByCode[area.code, default: 0] += squareMetres
            if let lastDay, square.firstOpened >= lastDay {
                lastWalkByCode[area.code, default: 0] += squareMetres
            }
            if square.firstOpened >= weekAgo {
                thisWeekByCode[area.code, default: 0] += squareMetres
            }
            if let centre = H3.center(of: square.cell) {
                // Every twentieth is plenty to find the middle of where
                // somebody has been, and a year of walking is a quarter of
                // a million squares.
                if pointsPerBorough[area.boroughCode]?.count ?? 0 < 4_000 {
                    pointsPerBorough[area.boroughCode, default: []].append(centre)
                }
            }
        }

        var boroughs: [Borough] = []
        for borough in geography.boroughs {
            let areas = geography.areas(in: borough.id)
            var neighborhoods: [Place] = []
            var parks: [Place] = []
            var openedHere = 0.0, openableHere = 0.0, lastWalkHere = 0.0, weekHere = 0.0
            for area in areas {
                let canOpen = openable.squareMetres(of: area.code) ?? 0
                let isOpen = min(openedByCode[area.code] ?? 0, canOpen)
                let place = Place(code: area.code, name: area.name, kind: area.kind,
                                  openedSquareMetres: isOpen,
                                  openableSquareMetres: canOpen,
                                  openedOnLastWalk: min(lastWalkByCode[area.code] ?? 0, canOpen))
                openedHere += isOpen
                openableHere += canOpen
                lastWalkHere += place.openedOnLastWalk
                weekHere += min(thisWeekByCode[area.code] ?? 0, canOpen)
                if area.kind == .park { parks.append(place) } else { neighborhoods.append(place) }
            }
            let order: (Place, Place) -> Bool = {
                $0.fraction == $1.fraction ? $0.name < $1.name : $0.fraction > $1.fraction
            }
            // Measured from the middle of where you have actually been in
            // this borough, so what it suggests is next door rather than
            // across the water.
            let been = pointsPerBorough[borough.code] ?? []
            let from = been.isEmpty ? Self.centroid(of: areas.map(\.centre))
                                    : Self.centroid(of: been)
            let nearest = areas
                .filter { (openedByCode[$0.code] ?? 0) <= 0 && $0.kind == .neighborhood
                          && openable.squareMetres(of: $0.code) != nil }
                .min { Geo.distance(from, $0.centre) < Geo.distance(from, $1.centre) }

            boroughs.append(Borough(borough: borough,
                                    openedSquareMetres: openedHere,
                                    openableSquareMetres: openableHere,
                                    openedOnLastWalk: lastWalkHere,
                                    openedThisWeek: weekHere,
                                    nearestUnvisited: nearest,
                                    nearestUnvisitedDistance: nearest.map {
                                        Geo.distance(from, $0.centre)
                                    },
                                    nearestUnvisitedBearing: nearest.map {
                                        Geo.bearing(from: from, to: $0.centre)
                                    },
                                    neighborhoods: neighborhoods.sorted(by: order),
                                    parks: parks.sorted(by: order)))
        }

        let everything = Double(opened.count) * squareMetres
        let cityOpened = boroughs.reduce(0) { $0 + $1.openedSquareMetres }
        return MapProgress(boroughs: boroughs.sorted { $0.fraction > $1.fraction },
                           openedSquareMetres: everything,
                           cityOpenedSquareMetres: cityOpened,
                           openableSquareMetres: openable.squareMetres(
                            of: geography.boroughs.flatMap { geography.areas(in: $0.id) }
                                .map(\.code)),
                           firstDay: byDay.keys.min(),
                           daysWithNewGround: byDay.count,
                           bestDay: best.map { Day(date: $0.key, squareMetres: $0.value) })
    }

    static func centroid(of points: [GeoCoordinate]) -> GeoCoordinate {
        guard !points.isEmpty else { return GeoCoordinate(latitude: 40.7, longitude: -73.95) }
        let latitude = points.reduce(0) { $0 + $1.latitude } / Double(points.count)
        let longitude = points.reduce(0) { $0 + $1.longitude } / Double(points.count)
        return GeoCoordinate(latitude: latitude, longitude: longitude)
    }

    /// Which borough is doing best, for copy that names somewhere that
    /// means something to you.
    public var busiestBorough: Borough? {
        boroughs.filter { $0.openedSquareMetres > 0 }.max {
            $0.openedSquareMetres != $1.openedSquareMetres
                ? $0.openedSquareMetres < $1.openedSquareMetres : $0.name > $1.name
        }
    }

    public func borough(_ id: String) -> Borough? { boroughs.first { $0.id == id } }

    /// Everything in the city that has any ground to open, for the screens
    /// that want one list rather than parks and neighbourhoods apart.
    public var everywhere: [Place] { boroughs.flatMap(\.everywhere) }



    /// One square of ground the map is showing as open, and when it first
    /// was.
    public struct OpenedSquare: Sendable, Hashable {
        public let cell: H3Cell
        public let firstOpened: Date
        public init(cell: H3Cell, firstOpened: Date) {
            self.cell = cell
            self.firstOpened = firstOpened
        }
    }
}

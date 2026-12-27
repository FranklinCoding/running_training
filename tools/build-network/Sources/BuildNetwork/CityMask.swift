import Foundation
import ReachCore

/// A coarse picture of which parts of the extract are New York.
///
/// The OpenStreetMap extract is a box: it brings in New Jersey, Westchester
/// and most of Nassau County along with the city, and they are more than half
/// of it. None of that belongs in the app, and leaving it in would cost tens
/// of megabytes to say nothing about anywhere anyone is walking.
///
/// Coarse on purpose. The margin is generous, because the edge of the city is
/// where the bridges are and a bridge has to stay walkable from end to end.
/// Trimming to the shoreline is the boundary file's job, not this one's.
struct CityMask {
    static let cellMetres = 500.0
    /// How far outside the city to keep. Enough for the full span of the
    /// George Washington Bridge and the approaches at both ends.
    static let marginCells = 5

    private var inside: Set<Int64> = []

    init(geography: Geography) {
        // Scanline-fill each area into the grid. A ring is small compared
        // with the grid, so this is a few hundred thousand cheap tests.
        var raw = Set<Int64>()
        for area in geography.areas {
            for ring in area.rings where ring.count >= 3 {
                fill(ring, into: &raw)
            }
        }
        // Grow it, so the water in between and the bridges over it are kept.
        for cell in raw {
            let x = cell / 1_000_003, y = cell % 1_000_003
            for dx in -Self.marginCells...Self.marginCells {
                for dy in -Self.marginCells...Self.marginCells {
                    inside.insert((x + Int64(dx)) * 1_000_003 + (y + Int64(dy)))
                }
            }
        }
    }

    private func key(latitude: Double, longitude: Double) -> Int64 {
        let y = Int64((latitude * metresPerDegreeLatitude / Self.cellMetres).rounded(.down))
        let x = Int64((longitude * metresPerDegreeLatitude * longitudeScale / Self.cellMetres).rounded(.down))
        return x * 1_000_003 + y
    }

    private func fill(_ ring: [GeoCoordinate], into cells: inout Set<Int64>) {
        var minLatitude = ring[0].latitude, maxLatitude = ring[0].latitude
        for point in ring {
            minLatitude = min(minLatitude, point.latitude)
            maxLatitude = max(maxLatitude, point.latitude)
        }
        let step = Self.cellMetres / metresPerDegreeLatitude / 2
        var latitude = minLatitude
        while latitude <= maxLatitude {
            // Where this line of latitude crosses the ring.
            var crossings: [Double] = []
            for index in ring.indices {
                let a = ring[index], b = ring[(index + 1) % ring.count]
                guard (a.latitude > latitude) != (b.latitude > latitude) else { continue }
                let t = (latitude - a.latitude) / (b.latitude - a.latitude)
                crossings.append(a.longitude + (b.longitude - a.longitude) * t)
            }
            crossings.sort()
            var pair = 0
            while pair + 1 < crossings.count {
                var longitude = crossings[pair]
                let end = crossings[pair + 1]
                let longitudeStep = step / longitudeScale
                while longitude <= end {
                    cells.insert(key(latitude: latitude, longitude: longitude))
                    longitude += longitudeStep
                }
                cells.insert(key(latitude: latitude, longitude: end))
                pair += 2
            }
            latitude += step
        }
    }

    func contains(_ point: Point) -> Bool {
        inside.contains(key(latitude: point.degreesLatitude, longitude: point.degreesLongitude))
    }
}

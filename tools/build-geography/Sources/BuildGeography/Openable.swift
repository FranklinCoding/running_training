import Foundation
import ReachCore

/// How much of each place could ever be opened.
///
/// The map opens streets, paths and the blocks they go round. So a
/// percentage for a neighbourhood has to be measured against the same
/// thing: not its land, which nobody can walk every square metre of, but
/// the ground this map would show as open if you walked every street in it.
/// Then 100% is a real thing that means "I have walked all of this", and
/// nothing can go over it, because what you have opened here is part of
/// what there is to open here.
///
/// Worked out once, here, because it is a property of the street map and
/// the city's boundaries and neither changes on a phone.
enum Openable {
    /// Five metres, the same grid the app counts opened ground on. Using
    /// the same grid for both sides is the whole point: a square counted
    /// one way in the numerator and another way in the denominator would
    /// let a neighbourhood finish at 97% or 103%.
    static let grid = ExploredNetwork.countingGrid

    static func measure(network: StreetNetwork, geography: Geography,
                        say: (String) -> Void) -> [String: Double] {
        // The city on a five metre grid, one bit a square. Four megabytes
        // for the whole of New York, against a gigabyte if these were kept
        // as numbers in a set.
        var south = 90.0, west = 180.0, north = -90.0, east = -180.0
        for index in 0..<network.nodes.count {
            let node = network.nodes[index]
            south = min(south, node.latitude); north = max(north, node.latitude)
            west = min(west, node.longitude); east = max(east, node.longitude)
        }
        let metresPerDegree = StreetNetwork.metresPerDegree
        let rows = Int((north - south) * metresPerDegree / grid) + 2
        let columns = Int((east - west) * metresPerDegree * StreetNetwork.longitudeScale / grid) + 2
        say("  grid \(rows) x \(columns) at \(Int(grid)) m")
        var open = [UInt64](repeating: 0, count: (rows * columns + 63) / 64)

        @inline(__always)
        func set(_ latitude: Double, _ longitude: Double) {
            let row = Int((latitude - south) * metresPerDegree / grid)
            let column = Int((longitude - west) * metresPerDegree
                             * StreetNetwork.longitudeScale / grid)
            guard row >= 0, row < rows, column >= 0, column < columns else { return }
            let bit = row * columns + column
            open[bit >> 6] |= (1 << UInt64(bit & 63))
        }

        /// A band of ground along a line, the way the map opens a street.
        func stamp(_ points: [GeoCoordinate], width: Double) {
            guard points.count >= 2 else { return }
            let half = width / 2
            let step = grid / 2
            for index in 1..<points.count {
                let a = points[index - 1], b = points[index]
                let metres = StreetNetwork.metres(a, b)
                let along = max(1, Int(metres / step))
                for s in 0...along {
                    let centre = Geo.interpolate(a, b, fraction: Double(s) / Double(along))
                    let reach = Int(half / step)
                    for dy in -reach...reach {
                        for dx in -reach...reach {
                            let offsetY = Double(dy) * step
                            let offsetX = Double(dx) * step
                            guard offsetY * offsetY + offsetX * offsetX <= half * half else {
                                continue
                            }
                            set(centre.latitude + offsetY / metresPerDegree,
                                centre.longitude + offsetX
                                    / (metresPerDegree * StreetNetwork.longitudeScale))
                        }
                    }
                }
            }
        }

        // Every street and path, at the width the map opens it. Sidewalks
        // and crossings open their parent street, so they add nothing of
        // their own — exactly as walking them does.
        var done = 0
        for index in 0..<network.edges.count {
            let edge = network.edges[index]
            if edge.parent >= 0 && edge.parent != Int32(index) { continue }
            stamp(network.points(of: Int32(index)), width: edge.kind.openedWidth)
            done += 1
            if done % 100_000 == 0 { say("  \(done) streets stamped") }
        }

        // And the blocks small enough to fill, because walking every street
        // round a block fills it.
        let acre = 4046.86
        var filled = 0
        for index in 0..<network.blocks.count where network.blocks[index].area <= 10 * acre {
            let ring = network.ring(of: index)
            guard ring.count >= 3 else { continue }
            stampRing(ring, set: set)
            filled += 1
        }
        say("  \(done) streets and \(filled) blocks")

        // Then share the squares out between the places they fall in.
        var total: [String: Double] = [:]
        let squareMetres = grid * grid
        var counted = 0
        for row in 0..<rows {
            let latitude = south + (Double(row) + 0.5) * grid / metresPerDegree
            for column in 0..<columns {
                let bit = row * columns + column
                guard open[bit >> 6] & (1 << UInt64(bit & 63)) != 0 else { continue }
                let longitude = west + (Double(column) + 0.5) * grid
                    / (metresPerDegree * StreetNetwork.longitudeScale)
                counted += 1
                guard let cell = H3.cell(at: GeoCoordinate(latitude: latitude,
                                                           longitude: longitude)),
                      let area = geography.area(of: cell) else { continue }
                total[area.code, default: 0] += squareMetres
            }
        }
        say("  \(counted) squares of openable ground, \(total.count) places")
        return total
    }

    /// Whether a point is inside an outline. Ray casting, which is all a
    /// block's outline needs: they are small and simple.
    private static func inside(_ ring: [GeoCoordinate], _ latitude: Double,
                               _ longitude: Double) -> Bool {
        var hit = false
        var j = ring.count - 1
        for i in 0..<ring.count {
            let a = ring[i], b = ring[j]
            if (a.latitude > latitude) != (b.latitude > latitude) {
                let at = (b.longitude - a.longitude) * (latitude - a.latitude)
                    / (b.latitude - a.latitude) + a.longitude
                if longitude < at { hit.toggle() }
            }
            j = i
        }
        return hit
    }

    /// Fills a block's outline.
    private static func stampRing(_ ring: [GeoCoordinate], set: (Double, Double) -> Void) {
        var south = 90.0, west = 180.0, north = -90.0, east = -180.0
        for point in ring {
            south = min(south, point.latitude); north = max(north, point.latitude)
            west = min(west, point.longitude); east = max(east, point.longitude)
        }
        let metresPerDegree = StreetNetwork.metresPerDegree
        let stepLatitude = grid / metresPerDegree
        let stepLongitude = grid / (metresPerDegree * StreetNetwork.longitudeScale)
        var latitude = south
        while latitude <= north {
            var longitude = west
            while longitude <= east {
                if inside(ring, latitude, longitude) { set(latitude, longitude) }
                longitude += stepLongitude
            }
            latitude += stepLatitude
        }
    }
}

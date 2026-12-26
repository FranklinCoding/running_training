import Foundation

// Geometry helpers used to build synthetic walks for test mode. Kept separate
// from `Geo.swift` so the recording path's maths stays untouched.
extension Geo {
    /// Initial bearing from `a` to `b`, in degrees clockwise from true north (0..<360).
    public static func bearing(from a: GeoCoordinate, to b: GeoCoordinate) -> Double {
        let lat1 = a.latitude * .pi / 180
        let lat2 = b.latitude * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let degrees = atan2(y, x) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    /// The point `metres` away from `origin` along `bearing` degrees from north.
    ///
    /// Equirectangular, like `interpolate`: over the block-sized steps test
    /// mode uses, the error is far below GPS noise.
    public static func destination(from origin: GeoCoordinate,
                                   metres: Double,
                                   bearing: Double) -> GeoCoordinate {
        let radians = bearing * .pi / 180
        let north = metres * cos(radians)
        let east = metres * sin(radians)
        let metresPerDegreeLatitude = 111_320.0
        let metresPerDegreeLongitude = metresPerDegreeLatitude * cos(origin.latitude * .pi / 180)
        return GeoCoordinate(latitude: origin.latitude + north / metresPerDegreeLatitude,
                             longitude: origin.longitude + east / max(1, metresPerDegreeLongitude))
    }

    /// Total length of a polyline in metres. Zero for fewer than two points.
    public static func pathLength(_ path: [GeoCoordinate]) -> Double {
        guard path.count > 1 else { return 0 }
        return zip(path, path.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
    }

    /// The point `metres` along a polyline, plus the bearing it is travelling.
    /// Past the end of the path, returns the final point and bearing.
    public static func point(along path: [GeoCoordinate],
                             metres: Double) -> (coordinate: GeoCoordinate, bearing: Double)? {
        guard let first = path.first else { return nil }
        guard path.count > 1 else { return (first, 0) }
        guard metres > 0 else { return (first, bearing(from: path[0], to: path[1])) }

        var travelled = 0.0
        for (a, b) in zip(path, path.dropFirst()) {
            let segment = distance(a, b)
            guard segment > 0 else { continue }
            if travelled + segment >= metres {
                let fraction = (metres - travelled) / segment
                return (interpolate(a, b, fraction: fraction), bearing(from: a, to: b))
            }
            travelled += segment
        }
        let last = path.count - 1
        return (path[last], bearing(from: path[last - 1], to: path[last]))
    }
}

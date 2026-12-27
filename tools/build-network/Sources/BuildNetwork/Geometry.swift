import Foundation

/// Metres per degree of latitude, near enough anywhere.
let metresPerDegreeLatitude = 111_320.0
/// New York is at about 40.7°, where a degree of longitude is this much
/// shorter than a degree of latitude. Everything here works in a flat plane
/// scaled by this: over a city the error is centimetres, and the cost of
/// doing it properly on four million points is minutes.
let longitudeScale = cos(40.7 * .pi / 180)

struct Point: Hashable {
    /// Whole microdegrees, which is about 11 cm — finer than any GPS fix
    /// and small enough to store in 32 bits.
    var latitude: Int32
    var longitude: Int32

    init(latitude: Int32, longitude: Int32) {
        self.latitude = latitude
        self.longitude = longitude
    }

    init(latitude: Double, longitude: Double) {
        self.latitude = Int32((latitude * 1e6).rounded())
        self.longitude = Int32((longitude * 1e6).rounded())
    }

    var degreesLatitude: Double { Double(latitude) / 1e6 }
    var degreesLongitude: Double { Double(longitude) / 1e6 }

    /// Metres east of the prime meridian and north of the equator, give or
    /// take. Only differences are ever used.
    var metres: (x: Double, y: Double) {
        (Double(longitude) / 1e6 * metresPerDegreeLatitude * longitudeScale,
         Double(latitude) / 1e6 * metresPerDegreeLatitude)
    }
}

func distance(_ a: Point, _ b: Point) -> Double {
    let (ax, ay) = a.metres, (bx, by) = b.metres
    return ((ax - bx) * (ax - bx) + (ay - by) * (ay - by)).squareRoot()
}

func length(of points: [Point]) -> Double {
    guard points.count > 1 else { return 0 }
    var total = 0.0
    for index in 1..<points.count { total += distance(points[index - 1], points[index]) }
    return total
}

/// Twice the signed area of a ring, in square metres. Positive means the
/// points wind anticlockwise.
func signedArea(of ring: [Point]) -> Double {
    guard ring.count > 2 else { return 0 }
    var total = 0.0
    var previous = ring[ring.count - 1].metres
    for point in ring {
        let current = point.metres
        total += (previous.x * current.y) - (current.x * previous.y)
        previous = current
    }
    return total / 2
}

/// The bearing of a segment in radians, folded to a half turn: a street
/// running north-east and one running south-west are the same street.
func axis(_ a: Point, _ b: Point) -> Double {
    let (ax, ay) = a.metres, (bx, by) = b.metres
    var angle = atan2(by - ay, bx - ax)
    if angle < 0 { angle += .pi }
    if angle >= .pi { angle -= .pi }
    return angle
}

/// How far apart two half-turn bearings are, never more than a quarter turn.
func axisDifference(_ a: Double, _ b: Double) -> Double {
    let raw = abs(a - b)
    return min(raw, .pi - raw)
}

/// The closest point on a segment, and how far away it is.
func project(_ point: Point, onto a: Point, _ b: Point) -> (distance: Double, along: Double) {
    let (px, py) = point.metres, (ax, ay) = a.metres, (bx, by) = b.metres
    let dx = bx - ax, dy = by - ay
    let squared = dx * dx + dy * dy
    guard squared > 0 else {
        let gap = ((px - ax) * (px - ax) + (py - ay) * (py - ay)).squareRoot()
        return (gap, 0)
    }
    var t = ((px - ax) * dx + (py - ay) * dy) / squared
    t = min(1, max(0, t))
    let cx = ax + t * dx, cy = ay + t * dy
    let gap = ((px - cx) * (px - cx) + (py - cy) * (py - cy)).squareRoot()
    return (gap, t * squared.squareRoot())
}

/// Douglas–Peucker, for geometry that is only ever drawn.
func simplify(_ points: [Point], tolerance: Double) -> [Point] {
    guard points.count > 2 else { return points }
    var keep = [Bool](repeating: false, count: points.count)
    keep[0] = true
    keep[points.count - 1] = true
    var stack = [(0, points.count - 1)]
    while let (first, last) = stack.popLast() {
        guard last > first + 1 else { continue }
        var worst = 0.0
        var worstIndex = first
        for index in (first + 1)..<last {
            let gap = project(points[index], onto: points[first], points[last]).distance
            if gap > worst { worst = gap; worstIndex = index }
        }
        if worst > tolerance {
            keep[worstIndex] = true
            stack.append((first, worstIndex))
            stack.append((worstIndex, last))
        }
    }
    return points.enumerated().filter { keep[$0.offset] }.map(\.element)
}

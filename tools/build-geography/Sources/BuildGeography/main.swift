import Foundation
import ReachCore

// `--openable <Network.bin> <Geography.bin> <Openable.bin>` works out how
// much of each borough, neighbourhood and park could ever be opened, so a
// percentage can be a share of that rather than of its land. It is a
// property of the street map and the city's boundaries, so it is worked
// out here and not on anybody's phone.
if CommandLine.arguments.count >= 5, CommandLine.arguments[1] == "--openable" {
    let networkURL = URL(fileURLWithPath: CommandLine.arguments[2])
    let geographyURL = URL(fileURLWithPath: CommandLine.arguments[3])
    let outURL = URL(fileURLWithPath: CommandLine.arguments[4])
    print("reading the street map")
    var network = try StreetNetwork(data: Data(contentsOf: networkURL))
    network.buildIndexIfNeeded()
    print("reading the city")
    let geography = try Geography(data: Data(contentsOf: geographyURL))
    print("measuring what can be opened")
    let totals = Openable.measure(network: network, geography: geography) { print($0) }

    var out = Data()
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
    out.append(contentsOf: Array("RCHO".utf8))
    u32(1)
    u32(UInt32(totals.count))
    for (code, metres) in totals.sorted(by: { $0.key < $1.key }) {
        let bytes = Array(code.utf8)
        out.append(UInt8(bytes.count))
        out.append(contentsOf: bytes)
        u32(UInt32(metres.rounded()))
    }
    try out.write(to: outURL, options: .atomic)
    let km = totals.values.reduce(0, +) / 1_000_000
    print(String(format: "wrote %d places, %.1f km2 of openable ground, %d bytes",
                 totals.count, km, out.count))
    exit(0)
}


// Turns NYC Open Data's 2020 Neighborhood Tabulation Areas into the one file
// the app bundles: which hexagon belongs to which area, how many hexagons each
// area holds, and an outline to draw it with.
//
// Run on a Mac. The phone never downloads anything and never does this work.
//
//   curl -L -o nta2020.geojson \
//     'https://data.cityofnewyork.us/api/geospatial/9nt8-h7nd?method=export&format=GeoJSON'
//   swift run -c release BuildGeography nta2020.geojson ../../Reach/Resources/Geography.bin
//
// The dataset is the shoreline-clipped one: its areas add up to 782.6 km²,
// against the city's published land area of 783.8 km². The water-included
// version would come to about 1,213 km². The tool checks this and refuses a
// file that looks like the wrong one, because the difference is invisible
// until every percentage in the app is wrong by a third.

// MARK: - The counting rules

/// What an area is, which decides how it is counted and where it is shown.
///
/// The rules, in one place, because they are the whole argument of this file:
///
/// - **Water** never appears: the dataset is clipped to the shoreline, so
///   there are no water polygons to leave out.
/// - **Airports** and **cemeteries** are dropped entirely. Their hexagons
///   belong to no area, so walking one neither counts towards a borough nor
///   makes a borough's total bigger. You cannot walk JFK's runways, and a
///   percentage should not pretend you might.
/// - **Parks** count towards their borough — Prospect Park is Brooklyn, and
///   walking it is exploring Brooklyn — but they are listed on their own,
///   because a park ranked among neighbourhoods reads as a neighbourhood.
/// - **Everything else** — the Navy Yard, Fort Totten, the UN, Rikers — is a
///   named place with a boundary, so it counts, and it is listed with the
///   neighbourhoods.
enum AreaKind: UInt8 {
    case neighborhood = 0
    case park = 1
    case other = 2

    /// NTAType, from the dataset's own metadata.
    static func of(_ ntaType: String) -> AreaKind? {
        switch ntaType {
        case "0": return .neighborhood          // residential or mixed
        case "9": return .park
        case "8": return nil                    // airport — excluded
        case "7": return nil                    // cemetery — excluded
        case "5", "6": return .other            // Rikers, rail yards, bases, the UN
        default: return .other
        }
    }
}

struct Ring {
    var points: [(lat: Double, lon: Double)]
}

/// One polygon: its outline, then any holes in it.
struct Shape {
    var outer: Ring
    var holes: [Ring]
}

struct Area {
    var code: String                 // NTA2020, e.g. "BK0101"
    var name: String
    var abbreviation: String
    var boroughCode: Int             // 1 MN, 2 BX, 3 BK, 4 QN, 5 SI
    var kind: AreaKind
    var publishedSquareMetres: Double
    var shapes: [Shape]
    var cells: Set<H3Cell> = []
    var compacted: [H3Cell] = []
}

// MARK: - Reading the dataset

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    FileHandle.standardError.write(Data("usage: BuildGeography <nta.geojson> <out.bin>\n".utf8))
    exit(2)
}
let inputURL = URL(fileURLWithPath: arguments[1])
let outputURL = URL(fileURLWithPath: arguments[2])

struct GeoJSON: Decodable {
    struct Feature: Decodable {
        struct Properties: Decodable {
            var nta2020: String
            var ntaname: String
            var ntaabbrev: String?
            var ntatype: String
            var borocode: String
            var boroname: String
            var shape_area: String
        }
        var properties: Properties
        var geometry: Geometry?
    }
    struct Geometry: Decodable {
        var type: String
        var coordinates: Coordinates
    }
    /// Polygon and MultiPolygon differ by one level of nesting.
    enum Coordinates: Decodable {
        case polygon([[[Double]]])
        case multi([[[[Double]]]])

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let multi = try? container.decode([[[[Double]]]].self) {
                self = .multi(multi)
            } else {
                self = .polygon(try container.decode([[[Double]]].self))
            }
        }

        /// GeoJSON gives [lon, lat]; everything after this is (lat, lon).
        var shapes: [Shape] {
            let polygons: [[[[Double]]]]
            switch self {
            case .polygon(let rings): polygons = [rings]
            case .multi(let many): polygons = many
            }
            return polygons.compactMap { rings in
                guard let first = rings.first else { return nil }
                func ring(_ points: [[Double]]) -> Ring {
                    Ring(points: points.compactMap {
                        $0.count >= 2 ? (lat: $0[1], lon: $0[0]) : nil
                    })
                }
                return Shape(outer: ring(first), holes: rings.dropFirst().map(ring))
            }
        }
    }
    var features: [Feature]
}

let raw = try Data(contentsOf: inputURL)
print("read \(raw.count / 1_024) KiB from \(inputURL.lastPathComponent)")
let geojson = try JSONDecoder().decode(GeoJSON.self, from: raw)
print("\(geojson.features.count) areas in the dataset")

// MARK: - Is this the right file?

let squareFeetToSquareMetres = 0.09290304
let datasetSquareKilometres = geojson.features.reduce(0.0) {
    $0 + (Double($1.properties.shape_area) ?? 0) * squareFeetToSquareMetres
} / 1e6
print(String(format: "dataset covers %.1f km²", datasetSquareKilometres))
guard datasetSquareKilometres > 700, datasetSquareKilometres < 850 else {
    FileHandle.standardError.write(Data("""
        This does not look like the shoreline-clipped NTA file: it covers \
        \(Int(datasetSquareKilometres)) km², and the clipped one covers about 783. \
        The water-included version is about 1,213 km².

        """.utf8))
    exit(1)
}

// MARK: - Sorting the areas out

var areas: [Area] = []
var excluded: [(name: String, type: String, boroughCode: Int, squareKilometres: Double)] = []

for feature in geojson.features {
    let properties = feature.properties
    let squareMetres = (Double(properties.shape_area) ?? 0) * squareFeetToSquareMetres
    guard let kind = AreaKind.of(properties.ntatype) else {
        excluded.append((properties.ntaname, properties.ntatype,
                         Int(properties.borocode) ?? 0, squareMetres / 1e6))
        continue
    }
    guard let geometry = feature.geometry else {
        FileHandle.standardError.write(Data("no geometry for \(properties.ntaname)\n".utf8))
        continue
    }
    areas.append(Area(code: properties.nta2020,
                      name: properties.ntaname,
                      abbreviation: properties.ntaabbrev ?? properties.ntaname,
                      boroughCode: Int(properties.borocode) ?? 0,
                      kind: kind,
                      publishedSquareMetres: squareMetres,
                      shapes: geometry.coordinates.shapes))
}

print("\nleft out of every total — \(excluded.count) areas, "
      + String(format: "%.1f km²:", excluded.reduce(0) { $0 + $1.squareKilometres }))
for area in excluded.sorted(by: { $0.squareKilometres > $1.squareKilometres }) {
    print(String(format: "   %-52s %5.2f km²  [NTAType %@]",
                 (area.name as NSString).utf8String!, area.squareKilometres, area.type))
}

// MARK: - Hexagons

// Each area's hexagons, by centre containment. Because the areas are a
// partition of the city's land, a hexagon's centre falls inside at most one
// of them, so no hexagon is ever counted towards two places.
print("\nfilling areas with hexagons at resolution \(H3.coverageResolution)…")

var owner: [H3Cell: Int] = [:]
var contested = 0

for index in areas.indices {
    var cells = Set<H3Cell>()
    for shape in areas[index].shapes {
        let outer = shape.outer.points.map { GeoCoordinate(latitude: $0.lat, longitude: $0.lon) }
        let holes = shape.holes.map { hole in
            hole.points.map { GeoCoordinate(latitude: $0.lat, longitude: $0.lon) }
        }
        guard outer.count >= 4 else { continue }
        for cell in H3.cells(covering: outer, holes: holes) { cells.insert(cell) }
    }
    for cell in cells {
        if let already = owner[cell], already != index {
            // Floating point on a shared edge, nothing more. Keeping the
            // first claim makes the result the same every run; the count
            // of these is printed so it can never grow unnoticed.
            contested += 1
            continue
        }
        owner[cell] = index
    }
    areas[index].cells = cells.filter { owner[$0] == index }
}

print("\(owner.count) hexagons placed, \(contested) on a shared edge resolved to the first claim")

// MARK: - Compacting

// A solid block of a thousand res-11 hexagons becomes the one res-7 hexagon
// covering it, so the phone can ask "which area is this in?" by looking up a
// hexagon's parents instead of searching a third of a million cells.
var compactedTotal = 0
for index in areas.indices {
    areas[index].compacted = H3.compact(Array(areas[index].cells))
    compactedTotal += areas[index].compacted.count
}
print("\(compactedTotal) cells after compacting "
      + String(format: "(%.1f%% of %d)", 100 * Double(compactedTotal) / Double(owner.count), owner.count))

// A compacted cell set must be read back by walking a hexagon's parents, so
// every compacted cell has to be findable that way. Check it here rather than
// discover it on a phone.
var minimumResolution = H3.coverageResolution
for area in areas {
    for cell in area.compacted { minimumResolution = min(minimumResolution, H3.resolution(of: cell)) }
}
print("coarsest cell is resolution \(minimumResolution)")

// MARK: - Outlines to draw with

/// Douglas–Peucker, with the tolerance in metres.
///
/// For drawing only. The counting is already done, and it was done against
/// the full-precision rings, so simplifying here cannot move a hexagon from
/// one borough to another — it can only make an outline on a four-inch
/// screen cheaper to draw.
func simplify(_ points: [(lat: Double, lon: Double)], tolerance: Double) -> [(lat: Double, lon: Double)] {
    guard points.count > 2 else { return points }
    let metresPerDegreeLatitude = 111_132.0
    let metresPerDegreeLongitude = 111_320.0 * cos(points[0].lat * .pi / 180)

    func distance(_ point: (lat: Double, lon: Double),
                  _ a: (lat: Double, lon: Double),
                  _ b: (lat: Double, lon: Double)) -> Double {
        let px = (point.lon - a.lon) * metresPerDegreeLongitude
        let py = (point.lat - a.lat) * metresPerDegreeLatitude
        let bx = (b.lon - a.lon) * metresPerDegreeLongitude
        let by = (b.lat - a.lat) * metresPerDegreeLatitude
        let lengthSquared = bx * bx + by * by
        guard lengthSquared > 0 else { return (px * px + py * py).squareRoot() }
        let t = max(0, min(1, (px * bx + py * by) / lengthSquared))
        let dx = px - t * bx, dy = py - t * by
        return (dx * dx + dy * dy).squareRoot()
    }

    var keep = [Bool](repeating: false, count: points.count)
    keep[0] = true
    keep[points.count - 1] = true
    var stack = [(0, points.count - 1)]
    while let (start, end) = stack.popLast() {
        guard end > start + 1 else { continue }
        var worst = 0.0, worstIndex = start
        for index in (start + 1)..<end {
            let d = distance(points[index], points[start], points[end])
            if d > worst { worst = d; worstIndex = index }
        }
        if worst > tolerance {
            keep[worstIndex] = true
            stack.append((start, worstIndex))
            stack.append((worstIndex, end))
        }
    }
    return points.enumerated().filter { keep[$0.offset] }.map(\.element)
}

let drawingTolerance = 25.0
var outlinePoints = 0, originalPoints = 0
var outlines: [[[(lat: Double, lon: Double)]]] = []   // [area][ring][point]
for area in areas {
    var rings: [[(lat: Double, lon: Double)]] = []
    for shape in area.shapes {
        originalPoints += shape.outer.points.count
        // Outlines only; a hole inside a neighbourhood is not something the
        // overview draws, and leaving them out halves the file again.
        let simplified = simplify(shape.outer.points, tolerance: drawingTolerance)
        guard simplified.count >= 3 else { continue }
        rings.append(simplified)
        outlinePoints += simplified.count
    }
    outlines.append(rings)
}
print("outlines simplified to \(drawingTolerance) m: \(originalPoints) points down to \(outlinePoints)")

// MARK: - What the areas add up to

let boroughNames = [1: "Manhattan", 2: "The Bronx", 3: "Brooklyn", 4: "Queens", 5: "Staten Island"]
// Published land areas, US Census Bureau 2020 gazetteer, in km².
let publishedLand: [Int: Double] = [1: 58.68, 2: 109.04, 3: 180.81, 4: 281.09, 5: 151.18]

// The published figure is the whole borough. What is counted is the whole
// borough minus the airports and cemeteries left out, so that is what the
// counted figure has to be compared against — and the gap after that is
// nothing but hexagons not fitting a coastline exactly.
print("\nborough totals")
print("   borough          hexagons   counted km²   published   less excluded   difference")
let hexagonArea = H3.averageArea()
for code in 1...5 {
    let hexagons = areas.filter { $0.boroughCode == code }.reduce(0) { $0 + $1.cells.count }
    let counted = Double(hexagons) * hexagonArea / 1e6
    let published = publishedLand[code] ?? 0
    let left = excluded.filter { $0.boroughCode == code }.reduce(0) { $0 + $1.squareKilometres }
    let expected = published - left
    print(String(format: "   %-16s %8d  %10.2f  %10.2f  %12.2f   %+8.2f%%",
                 (boroughNames[code]! as NSString).utf8String!,
                 hexagons, counted, published, expected,
                 100 * (counted - expected) / expected))
}

// MARK: - Writing it out

struct Writer {
    var data = Data()
    mutating func u8(_ value: UInt8) { data.append(value) }
    mutating func u16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    mutating func u32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    mutating func i32(_ value: Int32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    mutating func u64(_ value: UInt64) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    mutating func string(_ value: String) {
        let bytes = Array(value.utf8)
        precondition(bytes.count < 256, "name too long: \(value)")
        u8(UInt8(bytes.count))
        data.append(contentsOf: bytes)
    }
}

var writer = Writer()
writer.data.append(contentsOf: Array("RCHG".utf8))      // magic
writer.u16(1)                                            // format version
writer.u8(UInt8(H3.coverageResolution))
writer.u8(UInt8(minimumResolution))
writer.u16(UInt16(areas.count))

for (index, area) in areas.enumerated() {
    writer.string(area.code)
    writer.string(area.name)
    writer.string(area.abbreviation)
    writer.u8(UInt8(area.boroughCode))
    writer.u8(area.kind.rawValue)
    writer.u32(UInt32(area.cells.count))

    // The cells, compacted, smallest first so the file is the same every run.
    let cells = area.compacted.sorted()
    writer.u32(UInt32(cells.count))
    for cell in cells { writer.u64(cell) }

    // The outline, as whole microdegrees. A microdegree is about 11 cm:
    // far finer than a 25 m simplification, and half the size of a double.
    let rings = outlines[index]
    writer.u16(UInt16(rings.count))
    for ring in rings {
        writer.u32(UInt32(ring.count))
        for point in ring {
            writer.i32(Int32((point.lat * 1e6).rounded()))
            writer.i32(Int32((point.lon * 1e6).rounded()))
        }
    }
}

try writer.data.write(to: outputURL)
print("\nwrote \(writer.data.count / 1_024) KiB to \(outputURL.path)")

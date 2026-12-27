import Foundation

/// New York as the city itself draws it: the 2020 Neighborhood Tabulation
/// Areas, clipped to the shoreline, turned into hexagons on a Mac and
/// bundled with the app.
///
/// Nothing here is estimated. Every total is a count of real hexagons inside
/// a real boundary, and `tools/build-geography` is where they come from —
/// including which areas are left out and why. The phone downloads nothing.
///
/// What replaced what: this is what `PreviewGeography` was standing in for
/// while the design was being judged against generated walks. That divided a
/// published land area by one hexagon and treated a neighbourhood as a circle
/// around a hand-picked point, which was fine for a mock-up and is not
/// something to show anybody as a fact about their own walking.
public struct Geography: Sendable {

    // MARK: - What is in it

    public enum AreaKind: UInt8, Sendable {
        /// A residential or mixed neighbourhood.
        case neighborhood = 0
        /// A large park. Counted towards its borough, listed on its own.
        case park = 1
        /// A named place that is neither: the Navy Yard, Fort Totten, the
        /// UN, Rikers. Counted, and listed with the neighbourhoods.
        case other = 2
    }

    public struct Borough: Identifiable, Sendable, Hashable {
        /// 1 Manhattan, 2 The Bronx, 3 Brooklyn, 4 Queens, 5 Staten Island,
        /// matching the city's own BoroCode.
        public let code: Int
        public let id: String
        public let name: String
        /// What the city itself calls it in two letters, and what the sign
        /// on the borough page says.
        public let abbreviation: String
        /// Hexagons inside it, airports and cemeteries already left out.
        public let hexagonTotal: Int

        public var squareKilometres: Double {
            Double(hexagonTotal) * H3.averageArea() / 1_000_000
        }
    }

    public struct Area: Identifiable, Sendable, Hashable {
        /// NTA2020, e.g. "BK0101". Stable across releases of the dataset.
        public let code: String
        public let name: String
        public let abbreviation: String
        public let boroughCode: Int
        public let kind: AreaKind
        public let hexagonTotal: Int
        /// Where it is, for "the nearest one you have never been to".
        public let centre: GeoCoordinate
        /// Outlines to draw it with, simplified to 25 m. Holes are left
        /// out: a shape this size on a phone has no visible holes.
        public let rings: [[GeoCoordinate]]

        public var id: String { code }
        public var squareKilometres: Double {
            Double(hexagonTotal) * H3.averageArea() / 1_000_000
        }
    }

    public let boroughs: [Borough]
    public let areas: [Area]
    /// Compacted cell → index into `areas`. A solid block of a thousand
    /// res-11 hexagons is one entry here, which is why a city fits in
    /// 65,000 of them instead of 346,000.
    private let ownerByCell: [H3Cell: Int32]
    private let finestResolution: Int
    private let coarsestResolution: Int

    /// Hexagons that belong to no area at all: a bridge over the East
    /// River, a pier, a sliver the coastline cut off. They are explored
    /// ground and they are counted as such, but they belong to nowhere, so
    /// they can never push a percentage up.
    public static let nowhere: Int = -1

    // MARK: - Reading the bundled file

    public enum Problem: Error, CustomStringConvertible {
        case notGeographyData
        case unsupportedVersion(Int)
        case truncated

        public var description: String {
            switch self {
            case .notGeographyData: return "not a Reach geography file"
            case .unsupportedVersion(let version): return "geography format version \(version) is newer than this app"
            case .truncated: return "the geography file is cut short"
            }
        }
    }

    public init(data: Data) throws {
        var reader = Reader(data: data)
        guard try reader.magic() == "RCHG" else { throw Problem.notGeographyData }
        let version = Int(try reader.u16())
        guard version == 1 else { throw Problem.unsupportedVersion(version) }
        finestResolution = Int(try reader.u8())
        coarsestResolution = Int(try reader.u8())

        var areas: [Area] = []
        var owner: [H3Cell: Int32] = [:]
        let areaCount = Int(try reader.u16())
        areas.reserveCapacity(areaCount)
        owner.reserveCapacity(areaCount * 256)

        for index in 0..<areaCount {
            let code = try reader.string()
            let name = try reader.string()
            let abbreviation = try reader.string()
            let boroughCode = Int(try reader.u8())
            let kind = AreaKind(rawValue: try reader.u8()) ?? .other
            let hexagonTotal = Int(try reader.u32())

            let cellCount = Int(try reader.u32())
            for _ in 0..<cellCount {
                owner[try reader.u64()] = Int32(index)
            }

            var rings: [[GeoCoordinate]] = []
            var sumLatitude = 0.0, sumLongitude = 0.0, pointCount = 0.0
            let ringCount = Int(try reader.u16())
            for _ in 0..<ringCount {
                let points = Int(try reader.u32())
                var ring: [GeoCoordinate] = []
                ring.reserveCapacity(points)
                for _ in 0..<points {
                    let latitude = Double(try reader.i32()) / 1e6
                    let longitude = Double(try reader.i32()) / 1e6
                    ring.append(GeoCoordinate(latitude: latitude, longitude: longitude))
                    sumLatitude += latitude
                    sumLongitude += longitude
                    pointCount += 1
                }
                rings.append(ring)
            }

            let centre = pointCount > 0
                ? GeoCoordinate(latitude: sumLatitude / pointCount, longitude: sumLongitude / pointCount)
                : GeoCoordinate(latitude: 0, longitude: 0)
            areas.append(Area(code: code, name: name, abbreviation: abbreviation,
                              boroughCode: boroughCode, kind: kind, hexagonTotal: hexagonTotal,
                              centre: centre, rings: rings))
        }

        self.areas = areas
        self.ownerByCell = owner

        let names: [Int: (String, String, String)] = [
            1: ("manhattan", "Manhattan", "MN"),
            2: ("bronx", "The Bronx", "BX"),
            3: ("brooklyn", "Brooklyn", "BK"),
            4: ("queens", "Queens", "QN"),
            5: ("staten-island", "Staten Island", "SI"),
        ]
        boroughs = (1...5).compactMap { code in
            guard let (id, name, abbreviation) = names[code] else { return nil }
            let total = areas.filter { $0.boroughCode == code }.reduce(0) { $0 + $1.hexagonTotal }
            return Borough(code: code, id: id, name: name, abbreviation: abbreviation, hexagonTotal: total)
        }
    }

    // MARK: - Looking a hexagon up

    /// Which area a hexagon is in, or nil for ground that belongs to none.
    ///
    /// The cells are stored compacted, so this asks after the hexagon
    /// itself and then after each of its parents in turn. At most four
    /// dictionary lookups, however much of the city is stored.
    public func areaIndex(of cell: H3Cell) -> Int? {
        if let index = ownerByCell[cell] { return Int(index) }
        var resolution = min(H3.resolution(of: cell), finestResolution) - 1
        while resolution >= coarsestResolution {
            guard let parent = H3.parent(of: cell, resolution: resolution) else { return nil }
            if let index = ownerByCell[parent] { return Int(index) }
            resolution -= 1
        }
        return nil
    }

    public func area(of cell: H3Cell) -> Area? {
        areaIndex(of: cell).map { areas[$0] }
    }

    public func borough(of cell: H3Cell) -> Borough? {
        guard let area = area(of: cell) else { return nil }
        return boroughs.first { $0.code == area.boroughCode }
    }

    public func borough(id: String) -> Borough? {
        boroughs.first { $0.id == id }
    }

    /// Every area in a borough, parks and all.
    public func areas(in boroughID: String) -> [Area] {
        guard let borough = borough(id: boroughID) else { return [] }
        return areas.filter { $0.boroughCode == borough.code }
    }

    public var cityHexagonTotal: Int {
        boroughs.reduce(0) { $0 + $1.hexagonTotal }
    }

    // MARK: - A reader that cannot run off the end

    private struct Reader {
        let data: Data
        var offset = 0

        mutating func take(_ count: Int) throws -> Data {
            let start = data.startIndex + offset
            guard count >= 0, start + count <= data.endIndex else { throw Problem.truncated }
            offset += count
            return data[start..<(start + count)]
        }

        mutating func magic() throws -> String {
            String(decoding: try take(4), as: UTF8.self)
        }
        mutating func u8() throws -> UInt8 {
            try take(1).first ?? 0
        }
        mutating func u16() throws -> UInt16 {
            try take(2).reduce(UInt16(0)) { ($0 >> 8) | (UInt16($1) << 8) }
        }
        mutating func u32() throws -> UInt32 {
            var value: UInt32 = 0
            for (index, byte) in (try take(4)).enumerated() { value |= UInt32(byte) << (8 * index) }
            return value
        }
        mutating func i32() throws -> Int32 {
            Int32(bitPattern: try u32())
        }
        mutating func u64() throws -> UInt64 {
            var value: UInt64 = 0
            for (index, byte) in (try take(8)).enumerated() { value |= UInt64(byte) << (8 * index) }
            return value
        }
        mutating func string() throws -> String {
            let length = Int(try u8())
            return String(decoding: try take(length), as: UTF8.self)
        }
    }
}

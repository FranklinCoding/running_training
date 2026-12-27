import Foundation

/// The walkable network of New York: every street, sidewalk, park path,
/// plaza, stair and bridge you can walk on, and the blocks they bound.
///
/// Built on a Mac by `tools/build-network` from an OpenStreetMap extract and
/// bundled with the app. The phone downloads nothing, now or ever: asking a
/// server which street somebody is on is telling a server where somebody is.
///
/// Map data © OpenStreetMap contributors, ODbL 1.0.
public struct StreetNetwork: Sendable {
    /// What a way is. The order matches the builder's.
    public enum Kind: UInt8, Sendable, CaseIterable {
        case sidewalk = 0, crossing = 1, path = 2, steps = 3
        case plaza = 4, smallStreet = 5, street = 6, avenue = 7

        /// How wide the fog opens over it, end to end, in metres.
        ///
        /// A street opens from building front to building front: walking down
        /// one is not an experience of one kerb. These are New York's own
        /// right-of-way widths — sixty feet for a side street, a hundred for
        /// an avenue — rather than a guess. A path opens a little wider than
        /// the path, so that it still reads as a path.
        public var openedWidth: Double {
            switch self {
            case .sidewalk, .crossing, .smallStreet: return 18.3
            case .street: return 24.4
            case .avenue: return 30.5
            case .plaza: return 22
            case .path: return 8
            case .steps: return 6
            }
        }

        /// Whether a way of this kind bounds a block.
        public var isRoad: Bool {
            switch self {
            case .smallStreet, .street, .avenue, .plaza: return true
            default: return false
            }
        }

        /// How far a fix may sit from this way before the match doubts it.
        public var matchTolerance: Double {
            switch self {
            case .avenue: return 28
            case .street: return 24
            case .smallStreet, .plaza: return 20
            default: return 18
            }
        }
    }

    public struct Edge: Sendable {
        public var from: Int32
        public var to: Int32
        public var kind: Kind
        public var isBridge: Bool
        /// In metres.
        public var length: Double
        public var nameID: Int32
        /// The stretch of street this belongs to: itself for a roadway, its
        /// street for a sidewalk or crossing, -1 for a park path.
        public var parent: Int32
        /// Where along that street it runs, from 0 to 1. A sidewalk is cut
        /// into pieces at every crossing, so each piece covers only part of
        /// its street — and putting that part back in the right place is what
        /// makes walking round a block add up to the whole way round.
        public var parentFrom: Double
        public var parentTo: Double
        /// Where the points between its two ends live in the geometry blob.
        var geometryOffset: UInt32
    }

    public struct Block: Sendable {
        /// Square metres.
        public var area: Double
        var offset: UInt32
    }

    public private(set) var nodes: [GeoCoordinate] = []
    public private(set) var edges: [Edge] = []
    public private(set) var blocks: [Block] = []
    public private(set) var names: [String] = []

    /// Edges leaving each node, so walking the graph needs no search.
    public private(set) var outgoing: [[Int32]] = []
    /// The sidewalks and crossings that serve each stretch of street. A
    /// stretch is walked when the roadway or any of these is.
    public private(set) var servants: [Int32: [Int32]] = [:]
    /// Which blocks each stretch of street bounds.
    public private(set) var blocksAlong: [Int32: [Int32]] = [:]

    private var geometry: [UInt8] = []
    private var blockBytes: [UInt8] = []
    /// 100 m cells of edge ids.
    private var grid: [Int64: [Int32]] = [:]

    public enum Failure: Error { case notTheRightFile, truncated }

    // MARK: Reading

    public init(data: Data) throws {
        var reader = Reader(data: data)
        guard try reader.bytes(4) == Array("RCHN".utf8), try reader.u8() == 1 else {
            throw Failure.notTheRightFile
        }
        try reader.align(4)
        let nodeCount = Int(try reader.u32())
        let edgeCount = Int(try reader.u32())
        let blockCount = Int(try reader.u32())
        let nameCount = Int(try reader.u32())

        nodes.reserveCapacity(nodeCount)
        for _ in 0..<nodeCount {
            let latitude = Double(try reader.i32()) / 1e6
            let longitude = Double(try reader.i32()) / 1e6
            nodes.append(GeoCoordinate(latitude: latitude, longitude: longitude))
        }

        edges.reserveCapacity(edgeCount)
        for _ in 0..<edgeCount {
            let from = try reader.i32()
            let to = try reader.i32()
            guard let kind = Kind(rawValue: try reader.u8()) else { throw Failure.notTheRightFile }
            let bridge = try reader.u8() == 1
            let centimetres = try reader.u16()
            let nameID = try reader.i32()
            let parent = try reader.i32()
            let parentFrom = Double(try reader.u16()) / 65_535
            let parentTo = Double(try reader.u16()) / 65_535
            let offset = try reader.u32()
            edges.append(Edge(from: from, to: to, kind: kind, isBridge: bridge,
                              length: Double(centimetres) / 100, nameID: nameID,
                              parent: parent, parentFrom: parentFrom, parentTo: parentTo,
                              geometryOffset: offset))
        }

        blocks.reserveCapacity(blockCount)
        for _ in 0..<blockCount {
            let area = Double(try reader.u32())
            blocks.append(Block(area: area, offset: try reader.u32()))
        }

        names.reserveCapacity(nameCount)
        for _ in 0..<nameCount { names.append(try reader.string()) }
        try reader.align(4)
        geometry = try reader.bytes(Int(try reader.u32()))
        blockBytes = try reader.bytes(Int(try reader.u32()))

        try index()
    }

    /// Everything that is faster to work out once than to store.
    private mutating func index() throws {
        outgoing = [[Int32]](repeating: [], count: nodes.count)
        for (index, edge) in edges.enumerated() {
            guard Int(edge.from) < nodes.count, Int(edge.to) < nodes.count else {
                throw Failure.notTheRightFile
            }
            outgoing[Int(edge.from)].append(Int32(index))
            outgoing[Int(edge.to)].append(Int32(index))
        }

        for (index, edge) in edges.enumerated() where edge.parent >= 0 && edge.parent != Int32(index) {
            servants[edge.parent, default: []].append(Int32(index))
        }

        for blockIndex in blocks.indices {
            for edge in boundary(of: blockIndex) {
                blocksAlong[edge, default: []].append(Int32(blockIndex))
            }
        }

        // The spatial grid, built by walking each edge's geometry.
        for index in edges.indices {
            var seen = Set<Int64>()
            let points = points(of: Int32(index))
            guard points.count >= 2 else { continue }
            for step in 1..<points.count {
                let a = points[step - 1], b = points[step]
                let steps = max(1, Int(Self.metres(a, b) / 50))
                for t in 0...steps {
                    let fraction = Double(t) / Double(steps)
                    let key = Self.key(latitude: a.latitude + (b.latitude - a.latitude) * fraction,
                                       longitude: a.longitude + (b.longitude - a.longitude) * fraction)
                    if seen.insert(key).inserted { grid[key, default: []].append(Int32(index)) }
                }
            }
        }
    }

    // MARK: Geometry

    /// An edge's full geometry, both ends included.
    public func points(of edge: Int32) -> [GeoCoordinate] {
        let e = edges[Int(edge)]
        var result = [nodes[Int(e.from)]]
        var offset = Int(e.geometryOffset)
        guard offset + 2 <= geometry.count else { return [result[0], nodes[Int(e.to)]] }
        let count = Int(geometry[offset]) | (Int(geometry[offset + 1]) << 8)
        offset += 2
        result.reserveCapacity(count + 2)
        for _ in 0..<count {
            guard offset + 8 <= geometry.count else { break }
            let latitude = Self.int32(geometry, offset)
            let longitude = Self.int32(geometry, offset + 4)
            offset += 8
            result.append(GeoCoordinate(latitude: Double(latitude) / 1e6,
                                        longitude: Double(longitude) / 1e6))
        }
        result.append(nodes[Int(e.to)])
        return result
    }

    /// The stretches of street that bound a block.
    public func boundary(of block: Int) -> [Int32] {
        var offset = Int(blocks[block].offset)
        guard offset + 2 <= blockBytes.count else { return [] }
        let count = Int(blockBytes[offset]) | (Int(blockBytes[offset + 1]) << 8)
        offset += 2
        var result = [Int32]()
        result.reserveCapacity(count)
        for _ in 0..<count {
            guard offset + 4 <= blockBytes.count else { break }
            result.append(Self.int32(blockBytes, offset))
            offset += 4
        }
        return result
    }

    /// The outline of a block, for filling it in.
    public func ring(of block: Int) -> [GeoCoordinate] {
        var offset = Int(blocks[block].offset)
        guard offset + 2 <= blockBytes.count else { return [] }
        let boundaryCount = Int(blockBytes[offset]) | (Int(blockBytes[offset + 1]) << 8)
        offset += 2 + boundaryCount * 4
        guard offset + 2 <= blockBytes.count else { return [] }
        let count = Int(blockBytes[offset]) | (Int(blockBytes[offset + 1]) << 8)
        offset += 2
        var result = [GeoCoordinate]()
        result.reserveCapacity(count)
        for _ in 0..<count {
            guard offset + 8 <= blockBytes.count else { break }
            result.append(GeoCoordinate(latitude: Double(Self.int32(blockBytes, offset)) / 1e6,
                                        longitude: Double(Self.int32(blockBytes, offset + 4)) / 1e6))
            offset += 8
        }
        return result
    }

    public func name(of edge: Int32) -> String? {
        let id = edges[Int(edge)].nameID
        guard id >= 0, Int(id) < names.count else { return nil }
        return names[Int(id)]
    }

    /// The other end of an edge from one of its ends.
    public func other(_ edge: Int32, from node: Int32) -> Int32 {
        let e = edges[Int(edge)]
        return e.from == node ? e.to : e.from
    }

    // MARK: Finding

    /// Every edge whose cell is within `radius` of a coordinate.
    public func edges(near point: GeoCoordinate, radius: Double) -> [Int32] {
        let reach = Int(ceil(radius / 100))
        let metresPerDegree = 111_320.0
        let latitudeStep = 100 / metresPerDegree
        let longitudeStep = 100 / (metresPerDegree * cos(point.latitude * .pi / 180))
        var found = Set<Int32>()
        for dx in -reach...reach {
            for dy in -reach...reach {
                let key = Self.key(latitude: point.latitude + Double(dy) * latitudeStep,
                                   longitude: point.longitude + Double(dx) * longitudeStep)
                if let list = grid[key] { found.formUnion(list) }
            }
        }
        return Array(found)
    }

    /// Where on an edge a coordinate comes closest, in metres from its start,
    /// and how far away it is.
    public func closest(on edge: Int32, to point: GeoCoordinate) -> (distance: Double, along: Double) {
        let points = points(of: edge)
        guard points.count >= 2 else { return (.greatestFiniteMagnitude, 0) }
        var best = Double.greatestFiniteMagnitude
        var bestAlong = 0.0
        var travelled = 0.0
        for step in 1..<points.count {
            let a = points[step - 1], b = points[step]
            let segment = Self.metres(a, b)
            let (gap, along) = Self.project(point, a, b)
            if gap < best { best = gap; bestAlong = travelled + along }
            travelled += segment
        }
        return (best, bestAlong)
    }

    // MARK: Flat-plane arithmetic

    /// New York sits at about 40.7°, so a degree of longitude is this much
    /// shorter than a degree of latitude. Over a city, treating the plane as
    /// flat and scaled by this is accurate to centimetres and costs nothing.
    static let longitudeScale = cos(40.7 * .pi / 180)
    static let metresPerDegree = 111_320.0

    static func metres(_ a: GeoCoordinate, _ b: GeoCoordinate) -> Double {
        let dy = (a.latitude - b.latitude) * metresPerDegree
        let dx = (a.longitude - b.longitude) * metresPerDegree * longitudeScale
        return (dx * dx + dy * dy).squareRoot()
    }

    static func project(_ point: GeoCoordinate, _ a: GeoCoordinate,
                        _ b: GeoCoordinate) -> (distance: Double, along: Double) {
        let px = point.longitude * metresPerDegree * longitudeScale
        let py = point.latitude * metresPerDegree
        let ax = a.longitude * metresPerDegree * longitudeScale
        let ay = a.latitude * metresPerDegree
        let bx = b.longitude * metresPerDegree * longitudeScale
        let by = b.latitude * metresPerDegree
        let dx = bx - ax, dy = by - ay
        let squared = dx * dx + dy * dy
        guard squared > 0 else {
            return ((((px - ax) * (px - ax)) + ((py - ay) * (py - ay))).squareRoot(), 0)
        }
        var t = ((px - ax) * dx + (py - ay) * dy) / squared
        t = min(1, max(0, t))
        let cx = ax + t * dx, cy = ay + t * dy
        let gap = (((px - cx) * (px - cx)) + ((py - cy) * (py - cy))).squareRoot()
        return (gap, t * squared.squareRoot())
    }

    static func key(latitude: Double, longitude: Double) -> Int64 {
        let y = latitude * metresPerDegree
        let x = longitude * metresPerDegree * longitudeScale
        return Int64((x / 100).rounded(.down)) &* 1_000_003 &+ Int64((y / 100).rounded(.down))
    }

    static func int32(_ bytes: [UInt8], _ offset: Int) -> Int32 {
        Int32(bitPattern: UInt32(bytes[offset])
              | (UInt32(bytes[offset + 1]) << 8)
              | (UInt32(bytes[offset + 2]) << 16)
              | (UInt32(bytes[offset + 3]) << 24))
    }

    private struct Reader {
        let data: Data
        var offset = 0

        mutating func bytes(_ count: Int) throws -> [UInt8] {
            guard offset + count <= data.count else { throw Failure.truncated }
            defer { offset += count }
            return Array(data[data.startIndex + offset ..< data.startIndex + offset + count])
        }
        mutating func u8() throws -> UInt8 { try bytes(1)[0] }
        mutating func u16() throws -> UInt16 {
            let b = try bytes(2); return UInt16(b[0]) | (UInt16(b[1]) << 8)
        }
        mutating func u32() throws -> UInt32 {
            let b = try bytes(4)
            return UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
        }
        mutating func i32() throws -> Int32 { Int32(bitPattern: try u32()) }
        mutating func string() throws -> String {
            let count = Int(try u8())
            return String(decoding: try bytes(count), as: UTF8.self)
        }
        mutating func align(_ to: Int) throws {
            while offset % to != 0 { _ = try u8() }
        }
    }
}

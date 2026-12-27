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
        /// Where along that street it runs, from 0 to 1, in its own
        /// direction — so `parentFrom` may be the larger of the two when the
        /// sidewalk was mapped the opposite way round from its street.
        ///
        /// A sidewalk is cut into a piece per crossing, so each piece covers
        /// only part of its street, and putting that part back in the right
        /// place is what makes walking round a block add up to the whole way
        /// round rather than three quarters of it.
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

    /// Edges touching each node, flat, with `edgeStart` saying where each
    /// node's run begins. `outgoing` reads from it.
    private var edgeAt: [Int32] = []
    private var edgeStart: [Int32] = []

    /// The edges touching a node.
    public func outgoing(_ node: Int32) -> ArraySlice<Int32> {
        let index = Int(node)
        guard index + 1 < edgeStart.count else { return [] }
        return edgeAt[Int(edgeStart[index])..<Int(edgeStart[index + 1])]
    }
    private var servantAt: [Int32] = []
    private var servantStart: [Int32] = []
    private var blockAt: [Int32] = []
    private var blockStart: [Int32] = []

    /// The sidewalks and crossings that serve a stretch of street. A stretch
    /// is walked when the roadway or any of these is.
    public func servants(of street: Int32) -> ArraySlice<Int32> {
        let index = Int(street)
        guard index >= 0, index + 1 < servantStart.count else { return [] }
        return servantAt[Int(servantStart[index])..<Int(servantStart[index + 1])]
    }

    /// Which blocks a stretch of street bounds.
    public func blocksAlong(_ street: Int32) -> ArraySlice<Int32> {
        let index = Int(street)
        guard index >= 0, index + 1 < blockStart.count else { return [] }
        return blockAt[Int(blockStart[index])..<Int(blockStart[index + 1])]
    }

    /// The two blobs, as slices of the mapped file rather than copies of
    /// it.
    ///
    /// They are forty megabytes between them. Copying them into Swift
    /// arrays meant the whole street map was resident, dirty and
    /// unreclaimable, which is the one thing memory-mapping it was supposed
    /// to avoid: the system could not drop a page of it however badly it
    /// needed the room. As slices they share the mapping, so what is in
    /// memory is what has been looked at lately and the system can take the
    /// rest back whenever it likes.
    private var geometry = Data()
    private var blockBytes = Data()
    /// 100 m cells of edge ids, dense and flat.
    private var gridAt: [Int32] = []
    private var gridStart: [Int32] = []
    private var gridRows = 0
    private var gridColumns = 0
    private var gridSouth = 0.0
    private var gridWest = 0.0

    public enum Failure: Error { case notTheRightFile, truncated }

    // MARK: Reading

    public init(data: Data) throws {
        try data.withUnsafeBytes { raw in
            try self.read(raw, of: data)
        }
        try index()
    }

    /// Reads the tables straight out of the mapped bytes.
    ///
    /// Through a raw buffer rather than through `Data`'s subscript, because
    /// a million edges is eight million little reads and `Data` charges for
    /// each one. The difference is seconds.
    private mutating func read(_ raw: UnsafeRawBufferPointer, of data: Data) throws {
        var reader = Reader(raw: raw)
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
        geometry = reader.slice(Int(try reader.u32()), of: data)
        blockBytes = reader.slice(Int(try reader.u32()), of: data)
    }

    /// Everything that is faster to work out once than to store.
    ///
    /// All of it is counting and bucketing a million things, so it is written
    /// the way that sort of code has to be written to be quick: count first,
    /// then fill, into one flat array each, rather than a million small ones.
    /// Done the obvious way with arrays of arrays and a dictionary of arrays,
    /// this took seven and a half seconds, which is not a thing to do while
    /// somebody waits for a map.
    private mutating func index() throws {
        var mark = Date()
        func phase(_ name: String) {
            if Self.traceIndexing {
                print("INDEX \(name): \(String(format: "%.2f", Date().timeIntervalSince(mark))) s")
            }
            mark = Date()
        }
        phase("start")
        // Edges at each node, as one flat array with a start offset per node.
        var degree = [Int32](repeating: 0, count: nodes.count + 1)
        for edge in edges {
            guard Int(edge.from) < nodes.count, Int(edge.to) < nodes.count else {
                throw Failure.notTheRightFile
            }
            degree[Int(edge.from)] += 1
            degree[Int(edge.to)] += 1
        }
        edgeStart = [Int32](repeating: 0, count: nodes.count + 1)
        var running: Int32 = 0
        for node in 0..<nodes.count {
            edgeStart[node] = running
            running += degree[node]
        }
        edgeStart[nodes.count] = running
        edgeAt = [Int32](repeating: 0, count: Int(running))
        var cursor = edgeStart
        for (index, edge) in edges.enumerated() {
            edgeAt[Int(cursor[Int(edge.from)])] = Int32(index)
            cursor[Int(edge.from)] += 1
            edgeAt[Int(cursor[Int(edge.to)])] = Int32(index)
            cursor[Int(edge.to)] += 1
        }
        phase("node edges")

        // Sidewalks per street, and blocks per street.
        //
        // Written out longhand, with no closures anywhere near the arrays.
        // The tidy version took a closure that filled a captured array, and
        // a captured array is no longer uniquely referenced — so every one
        // of four million `counts[cell] += 1` copied the whole array first.
        // Loading went from under a second to seven minutes, for code that
        // looked better.
        // The same test in both passes, counting and filling. A street is
        // its own parent, so counting those and not filling them left a
        // hole in every street's run of sidewalks, and the hole read as
        // edge zero — which is a street, and a street is nobody's sidewalk.
        var servantCounts = [Int32](repeating: 0, count: edges.count + 1)
        for (index, edge) in edges.enumerated()
        where edge.parent >= 0 && edge.parent != Int32(index) {
            servantCounts[Int(edge.parent)] += 1
        }
        servantStart = [Int32](repeating: 0, count: edges.count + 1)
        var running2: Int32 = 0
        for index in 0..<edges.count {
            servantStart[index] = running2
            running2 += servantCounts[index]
        }
        servantStart[edges.count] = running2
        servantAt = [Int32](repeating: 0, count: Int(running2))
        var servantCursor = servantStart
        for (index, edge) in edges.enumerated()
        where edge.parent >= 0 && edge.parent != Int32(index) {
            servantAt[Int(servantCursor[Int(edge.parent)])] = Int32(index)
            servantCursor[Int(edge.parent)] += 1
        }

        var boundaryEdges: [Int32] = []
        var boundaryBlocks: [Int32] = []
        boundaryEdges.reserveCapacity(blocks.count * 5)
        boundaryBlocks.reserveCapacity(blocks.count * 5)
        for blockIndex in blocks.indices {
            for edge in boundary(of: blockIndex) {
                boundaryEdges.append(edge)
                boundaryBlocks.append(Int32(blockIndex))
            }
        }
        var blockCounts = [Int32](repeating: 0, count: edges.count + 1)
        for edge in boundaryEdges where Int(edge) < edges.count { blockCounts[Int(edge)] += 1 }
        blockStart = [Int32](repeating: 0, count: edges.count + 1)
        var running3: Int32 = 0
        for index in 0..<edges.count {
            blockStart[index] = running3
            running3 += blockCounts[index]
        }
        blockStart[edges.count] = running3
        blockAt = [Int32](repeating: 0, count: Int(running3))
        var blockCursor = blockStart
        for position in boundaryEdges.indices where Int(boundaryEdges[position]) < edges.count {
            let edge = Int(boundaryEdges[position])
            blockAt[Int(blockCursor[edge])] = boundaryBlocks[position]
            blockCursor[edge] += 1
        }

        phase("servants and blocks")

        // The spatial grid.
        //
        // A dense one. The city is about 61 km by 53 km, so at 100 m that is
        // 610 by 530 cells — a third of a million, which is an array. A
        // dictionary of half a million small arrays is what made the first
        // version of this slow.
        var south = 90.0, north = -90.0, west = 180.0, east = -180.0
        for node in nodes {
            south = min(south, node.latitude); north = max(north, node.latitude)
            west = min(west, node.longitude); east = max(east, node.longitude)
        }
        gridSouth = south - 0.01
        gridWest = west - 0.01
        gridRows = max(1, Int((north - south + 0.02) * Self.metresPerDegree / 100) + 1)
        gridColumns = max(1, Int((east - west + 0.02) * Self.metresPerDegree
                                 * Self.longitudeScale / 100) + 1)
        phase("grid bounds \(gridRows)x\(gridColumns)")

        // Which cells each edge passes through, as two flat arrays.
        var cellOf: [Int32] = []
        var edgeOf: [Int32] = []
        cellOf.reserveCapacity(edges.count * 3)
        edgeOf.reserveCapacity(edges.count * 3)
        var scratch: [Int32] = []
        for index in edges.indices {
            let edge = edges[index]
            scratch.removeAll(keepingCapacity: true)
            if edge.length <= 80 {
                cells(between: nodes[Int(edge.from)], and: nodes[Int(edge.to)], into: &scratch)
            } else {
                let shape = points(of: Int32(index))
                for step in 1..<max(2, shape.count) {
                    cells(between: shape[step - 1], and: shape[min(step, shape.count - 1)],
                          into: &scratch)
                }
            }
            for cell in scratch {
                cellOf.append(cell)
                edgeOf.append(Int32(index))
            }
        }
        phase("grid walked, \(cellOf.count) entries")

        var cellCounts = [Int32](repeating: 0, count: gridRows * gridColumns + 1)
        for cell in cellOf { cellCounts[Int(cell)] += 1 }
        gridStart = [Int32](repeating: 0, count: gridRows * gridColumns + 1)
        var running4: Int32 = 0
        for cell in 0..<(gridRows * gridColumns) {
            gridStart[cell] = running4
            running4 += cellCounts[cell]
        }
        gridStart[gridRows * gridColumns] = running4
        gridAt = [Int32](repeating: 0, count: Int(running4))
        var gridCursor = gridStart
        for position in cellOf.indices {
            let cell = Int(cellOf[position])
            gridAt[Int(gridCursor[cell])] = edgeOf[position]
            gridCursor[cell] += 1
        }
        phase("grid filled")
    }

    /// Every grid cell the straight line between two points crosses, added
    /// to a scratch list. Takes the list `inout` rather than a closure, for
    /// the reason written above.
    private func cells(between a: GeoCoordinate, and b: GeoCoordinate, into found: inout [Int32]) {
        let steps = max(1, min(400, Int(Self.metres(a, b) / 50)))
        var last: Int32 = -1
        for t in 0...steps {
            let fraction = Double(t) / Double(steps)
            let cell = self.cell(latitude: a.latitude + (b.latitude - a.latitude) * fraction,
                                 longitude: a.longitude + (b.longitude - a.longitude) * fraction)
            guard cell >= 0, Int32(cell) != last else { continue }
            last = Int32(cell)
            found.append(Int32(cell))
        }
    }

    private func cell(latitude: Double, longitude: Double) -> Int {
        let row = Int((latitude - gridSouth) * Self.metresPerDegree / 100)
        let column = Int((longitude - gridWest) * Self.metresPerDegree * Self.longitudeScale / 100)
        guard row >= 0, row < gridRows, column >= 0, column < gridColumns else { return -1 }
        return row * gridColumns + column
    }

    /// Prints how long each part of the indexing took. Off unless a test
    /// turns it on.
    nonisolated(unsafe) public static var traceIndexing = false

    // MARK: Geometry

    /// An edge's full geometry, both ends included.
    public func points(of edge: Int32) -> [GeoCoordinate] {
        let e = edges[Int(edge)]
        var result = [nodes[Int(e.from)]]
        var offset = Int(e.geometryOffset)
        guard offset + 2 <= geometry.count else { return [result[0], nodes[Int(e.to)]] }
        let count = Self.byte(geometry, offset) | (Self.byte(geometry, offset + 1) << 8)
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
        let count = Self.byte(blockBytes, offset) | (Self.byte(blockBytes, offset + 1) << 8)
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
        let boundaryCount = Self.byte(blockBytes, offset) | (Self.byte(blockBytes, offset + 1) << 8)
        offset += 2 + boundaryCount * 4
        guard offset + 2 <= blockBytes.count else { return [] }
        let count = Self.byte(blockBytes, offset) | (Self.byte(blockBytes, offset + 1) << 8)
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
        let row = Int((point.latitude - gridSouth) * Self.metresPerDegree / 100)
        let column = Int((point.longitude - gridWest) * Self.metresPerDegree
                         * Self.longitudeScale / 100)
        var found = Set<Int32>()
        for dy in -reach...reach {
            let r = row + dy
            guard r >= 0, r < gridRows else { continue }
            for dx in -reach...reach {
                let c = column + dx
                guard c >= 0, c < gridColumns else { continue }
                let cell = r * gridColumns + c
                found.formUnion(gridAt[Int(gridStart[cell])..<Int(gridStart[cell + 1])])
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

    static func int32(_ bytes: Data, _ offset: Int) -> Int32 {
        let base = bytes.startIndex + offset
        return Int32(bitPattern: UInt32(bytes[base])
                     | (UInt32(bytes[base + 1]) << 8)
                     | (UInt32(bytes[base + 2]) << 16)
                     | (UInt32(bytes[base + 3]) << 24))
    }

    /// One byte of a blob, counted from the start of the blob and not from
    /// wherever in the file it happens to live.
    static func byte(_ bytes: Data, _ offset: Int) -> Int {
        Int(bytes[bytes.startIndex + offset])
    }

    private struct Reader {
        let raw: UnsafeRawBufferPointer
        var offset = 0

        mutating func bytes(_ count: Int) throws -> [UInt8] {
            guard count >= 0, offset + count <= raw.count else { throw Failure.truncated }
            defer { offset += count }
            return [UInt8](UnsafeRawBufferPointer(rebasing: raw[offset..<(offset + count)]))
        }
        mutating func u8() throws -> UInt8 {
            guard offset < raw.count else { throw Failure.truncated }
            defer { offset += 1 }
            return raw[offset]
        }
        mutating func u16() throws -> UInt16 {
            guard offset + 2 <= raw.count else { throw Failure.truncated }
            defer { offset += 2 }
            return UInt16(raw[offset]) | (UInt16(raw[offset + 1]) << 8)
        }
        mutating func u32() throws -> UInt32 {
            guard offset + 4 <= raw.count else { throw Failure.truncated }
            defer { offset += 4 }
            return UInt32(raw[offset]) | (UInt32(raw[offset + 1]) << 8)
                | (UInt32(raw[offset + 2]) << 16) | (UInt32(raw[offset + 3]) << 24)
        }
        mutating func i32() throws -> Int32 { Int32(bitPattern: try u32()) }
        mutating func string() throws -> String {
            let count = Int(try u8())
            guard offset + count <= raw.count else { throw Failure.truncated }
            defer { offset += count }
            return String(decoding: UnsafeRawBufferPointer(rebasing: raw[offset..<(offset + count)]),
                          as: UTF8.self)
        }
        mutating func align(_ to: Int) throws {
            while offset % to != 0 { _ = try u8() }
        }

        /// A window onto the file rather than a copy of part of it.
        mutating func slice(_ count: Int, of data: Data) -> Data {
            let start = min(offset, data.count)
            let end = min(offset + max(0, count), data.count)
            offset = end
            // A slice, which shares the mapping. `subdata(in:)` looks like
            // the same thing and copies the bytes, which is how the first
            // attempt at this saved nothing at all.
            return data[(data.startIndex + start)..<(data.startIndex + end)]
        }
    }
}

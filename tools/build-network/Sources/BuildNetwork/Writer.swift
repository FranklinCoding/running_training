import Foundation

/// Writes the file the app bundles.
///
/// Laid out so the phone can memory-map it and read what it needs: fixed
/// width arrays first, variable length geometry after, with offsets. Nothing
/// is parsed at launch beyond the header.
struct Writer {
    var bytes = [UInt8]()

    mutating func u8(_ value: UInt8) { bytes.append(value) }
    mutating func u16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) } }
    mutating func u32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) } }
    mutating func i32(_ value: Int32) { withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) } }

    mutating func string(_ value: String) {
        let utf8 = Array(value.utf8.prefix(255))
        u8(UInt8(utf8.count))
        bytes.append(contentsOf: utf8)
    }

    mutating func align(_ to: Int) {
        while bytes.count % to != 0 { u8(0) }
    }
}

enum NetworkFile {
    static let magic: [UInt8] = Array("RCHN".utf8)
    static let version: UInt8 = 1

    static func write(graph: Graph, parent: [Parentage.Span], blocks: [Block],
                      to url: URL) throws -> Int {
        var w = Writer()
        w.bytes.append(contentsOf: magic)
        w.u8(version)
        w.align(4)
        w.u32(UInt32(graph.coordinates.count))
        w.u32(UInt32(graph.edges.count))
        w.u32(UInt32(blocks.count))
        w.u32(UInt32(graph.names.count))

        // Nodes: latitude and longitude in microdegrees.
        for point in graph.coordinates { w.i32(point.latitude); w.i32(point.longitude) }

        // Edges: ends, kind, flags, name, parent, length in centimetres, and
        // where the geometry lives.
        var geometryOffsets = [UInt32]()
        var geometryBytes = Writer()
        for edge in graph.edges {
            geometryOffsets.append(UInt32(geometryBytes.bytes.count))
            // The ends are in the node table already; store what is between.
            let middle = edge.points.dropFirst().dropLast()
            geometryBytes.u16(UInt16(min(middle.count, 65_535)))
            for point in middle.prefix(65_535) {
                geometryBytes.i32(point.latitude); geometryBytes.i32(point.longitude)
            }
        }
        for (index, edge) in graph.edges.enumerated() {
            w.i32(edge.from)
            w.i32(edge.to)
            w.u8(edge.kind.rawValue)
            w.u8(edge.isBridge ? 1 : 0)
            w.u16(UInt16(min(65_535, Int((edge.length * 100).rounded()))))
            w.i32(edge.nameID)
            w.i32(parent[index].parent)
            // Where along the street it runs, in sixty-five-thousandths: about
            // a centimetre on a block, which is finer than any of this needs.
            w.u16(UInt16((parent[index].from * 65_535).rounded()))
            w.u16(UInt16((parent[index].to * 65_535).rounded()))
            w.u32(geometryOffsets[index])
        }

        // Blocks: area in square metres, the stretches of street that bound
        // them, and a ring to draw them with.
        var blockOffsets = [UInt32]()
        var blockBytes = Writer()
        for block in blocks {
            blockOffsets.append(UInt32(blockBytes.bytes.count))
            // Only the stretches, de-duplicated: a dead end on the boundary
            // is walked out and back, and counting it twice would make the
            // block impossible to close.
            var seen = Set<Int32>()
            let boundary = block.boundary.filter { seen.insert($0).inserted }
            blockBytes.u16(UInt16(min(boundary.count, 65_535)))
            for edge in boundary.prefix(65_535) { blockBytes.i32(edge) }
            let ring = block.ring
            blockBytes.u16(UInt16(min(ring.count, 65_535)))
            for point in ring.prefix(65_535) {
                blockBytes.i32(point.latitude); blockBytes.i32(point.longitude)
            }
        }
        for (index, block) in blocks.enumerated() {
            w.u32(UInt32(min(Double(UInt32.max), block.area.rounded())))
            w.u32(blockOffsets[index])
        }

        for name in graph.names { w.string(name) }
        w.align(4)
        w.u32(UInt32(geometryBytes.bytes.count))
        w.bytes.append(contentsOf: geometryBytes.bytes)
        w.u32(UInt32(blockBytes.bytes.count))
        w.bytes.append(contentsOf: blockBytes.bytes)

        try Data(w.bytes).write(to: url)
        return w.bytes.count
    }
}

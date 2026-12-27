import CH3

public typealias H3Cell = UInt64

/// Thin Swift wrapper over the vendored H3 C library.
public enum H3 {
    /// The resolution Reach uses for coverage: hexagons ~43 m across, ~2,150 m².
    public static let coverageResolution = 11

    public static func cell(at coordinate: GeoCoordinate, resolution: Int = coverageResolution) -> H3Cell? {
        var point = LatLng(lat: degsToRads(coordinate.latitude), lng: degsToRads(coordinate.longitude))
        var out: H3Index = 0
        guard CH3.latLngToCell(&point, Int32(resolution), &out) == 0 else { return nil }
        return out
    }

    public static func center(of cell: H3Cell) -> GeoCoordinate? {
        var point = LatLng()
        guard CH3.cellToLatLng(cell, &point) == 0 else { return nil }
        return GeoCoordinate(latitude: radsToDegs(point.lat), longitude: radsToDegs(point.lng))
    }

    /// Corner points of the cell, counter-clockwise. Empty for an invalid cell.
    public static func boundary(of cell: H3Cell) -> [GeoCoordinate] {
        var boundary = CellBoundary()
        guard CH3.cellToBoundary(cell, &boundary) == 0 else { return [] }
        let count = Int(boundary.numVerts)
        return withUnsafeBytes(of: boundary.verts) { raw in
            let verts = raw.bindMemory(to: LatLng.self)
            return (0..<count).map {
                GeoCoordinate(latitude: radsToDegs(verts[$0].lat), longitude: radsToDegs(verts[$0].lng))
            }
        }
    }

    public static func isValid(_ cell: H3Cell) -> Bool {
        CH3.isValidCell(cell) != 0
    }

    public static func resolution(of cell: H3Cell) -> Int {
        Int(CH3.getResolution(cell))
    }

    public static func areNeighbors(_ a: H3Cell, _ b: H3Cell) -> Bool {
        var out: Int32 = 0
        guard CH3.areNeighborCells(a, b, &out) == 0 else { return false }
        return out != 0
    }

    /// Average hexagon area at a resolution, in square metres.
    public static func averageArea(resolution: Int = coverageResolution) -> Double {
        var out: Double = 0
        _ = CH3.getHexagonAreaAvgM2(Int32(resolution), &out)
        return out
    }
}

// MARK: - Parents and areas

public extension H3 {
    /// The cell at a coarser resolution that contains this one.
    ///
    /// This is what makes the bundled geography cheap to read. An area's
    /// cells are stored compacted — a solid block of a thousand res-11
    /// hexagons is kept as the one res-7 hexagon covering it — so looking
    /// up which area a hexagon is in means asking after its parents rather
    /// than searching a third of a million cells.
    static func parent(of cell: H3Cell, resolution: Int) -> H3Cell? {
        var out: H3Index = 0
        guard CH3.cellToParent(cell, Int32(resolution), &out) == 0 else { return nil }
        return out
    }

    /// Every cell whose centre falls inside the polygon, at the given
    /// resolution. Holes are cut out.
    ///
    /// Centre containment is what makes areas a partition: neighbouring
    /// areas share an edge, and a hexagon's centre can only be on one side
    /// of it, so no hexagon is counted twice.
    ///
    /// Only used by `tools/build-geography`; the phone reads the result.
    static func cells(covering ring: [GeoCoordinate], holes: [[GeoCoordinate]] = [],
                      resolution: Int = coverageResolution) -> [H3Cell] {
        guard ring.count >= 3 else { return [] }

        // Laid out by hand rather than with nested `withUnsafe…` calls: H3
        // wants an array of loops, each holding a pointer into its own
        // vertex array, and nesting one buffer access inside another over
        // the same values is an exclusivity violation at run time.
        func convert(_ points: [GeoCoordinate]) -> UnsafeMutablePointer<LatLng> {
            let buffer = UnsafeMutablePointer<LatLng>.allocate(capacity: points.count)
            for (index, point) in points.enumerated() {
                buffer[index] = LatLng(lat: degsToRads(point.latitude),
                                       lng: degsToRads(point.longitude))
            }
            return buffer
        }

        let outer = convert(ring)
        let holeBuffers = holes.filter { $0.count >= 3 }.map { (convert($0), $0.count) }
        let loops = UnsafeMutablePointer<GeoLoop>.allocate(capacity: max(1, holeBuffers.count))
        for (index, hole) in holeBuffers.enumerated() {
            loops[index] = GeoLoop(numVerts: Int32(hole.1), verts: hole.0)
        }
        defer {
            outer.deallocate()
            for hole in holeBuffers { hole.0.deallocate() }
            loops.deallocate()
        }

        var polygon = GeoPolygon(geoloop: GeoLoop(numVerts: Int32(ring.count), verts: outer),
                                 numHoles: Int32(holeBuffers.count),
                                 holes: holeBuffers.isEmpty ? nil : loops)
        var maximum: Int64 = 0
        guard CH3.maxPolygonToCellsSize(&polygon, Int32(resolution), 0, &maximum) == 0,
              maximum > 0 else { return [] }
        var out = [H3Index](repeating: 0, count: Int(maximum))
        guard CH3.polygonToCells(&polygon, Int32(resolution), 0, &out) == 0 else { return [] }
        return out.filter { $0 != 0 }
    }

    /// The same ground, said in as few cells as possible: any group of
    /// seven children that is complete becomes its parent, repeatedly.
    ///
    /// Only used by `tools/build-geography`.
    static func compact(_ cells: [H3Cell]) -> [H3Cell] {
        guard !cells.isEmpty else { return [] }
        var input = cells
        var out = [H3Index](repeating: 0, count: cells.count)
        let error = input.withUnsafeMutableBufferPointer { buffer in
            CH3.compactCells(buffer.baseAddress, &out, Int64(buffer.count))
        }
        guard error == 0 else { return cells }
        return out.filter { $0 != 0 }
    }
}

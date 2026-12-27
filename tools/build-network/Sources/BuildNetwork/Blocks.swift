import Foundation

/// A city block: a face of the street graph.
struct Block {
    var ring: [Point]
    var area: Double
    /// The edges that bound it, which is what "walked all the way around" is
    /// measured against.
    var boundary: [Int32]
    var perimeter: Double
}

/// Finds the blocks by walking the faces of the road graph.
///
/// The standard trick: stand on a directed edge, arrive at its far end, and
/// leave by the edge that comes next clockwise from the one you came in on.
/// Keep doing that and you trace one face and come back to where you began.
/// Do it from every directed edge and you have every face exactly once.
///
/// Faces that wind the wrong way are the outsides of things rather than
/// blocks, and the biggest of all is the outside of the whole city.
enum BlockFinder {
    /// Nothing larger than this is a block at all. Central Park is not a
    /// block; neither is the bay enclosed by a coastal road. Ten acres is
    /// where filling stops, and that is a setting on the phone — this is
    /// only the limit of what is worth storing.
    static let largest = 400_000.0  // about 99 acres

    static func find(in graph: Graph) -> [Block] {
        // Only roads bound blocks. Sidewalks run in pairs down both sides of
        // every street, and using them would make each street into a long
        // thin "block" of its own roadway.
        let isRoad = graph.edges.map(\.kind.isRoad)

        // At each node, its road edges in order of the bearing they leave by.
        var fan = [[(edge: Int32, bearing: Double)]](repeating: [], count: graph.coordinates.count)
        for (nodeIndex, edges) in graph.outgoing.enumerated() {
            let node = Int32(nodeIndex)
            var entries: [(Int32, Double)] = []
            for edge in edges where isRoad[Int(edge)] {
                let e = graph.edges[Int(edge)]
                // The bearing of the first step away from this node, not of
                // the whole edge: a crescent leaves in a different direction
                // from the one it ends in.
                let points = e.from == node ? e.points : e.points.reversed().map { $0 }
                guard points.count >= 2 else { continue }
                let (ax, ay) = points[0].metres, (bx, by) = points[1].metres
                entries.append((edge, atan2(by - ay, bx - ax)))
            }
            fan[nodeIndex] = entries.sorted { $0.1 < $1.1 }
        }

        // A directed edge is identified by the edge and which way along it.
        var used = [Bool](repeating: false, count: graph.edges.count * 2)
        var blocks: [Block] = []

        func key(_ edge: Int32, forward: Bool) -> Int { Int(edge) * 2 + (forward ? 0 : 1) }

        for start in 0..<graph.edges.count where isRoad[start] {
            for forward in [true, false] {
                guard !used[key(Int32(start), forward: forward)] else { continue }
                var ring: [Point] = []
                var boundary: [Int32] = []
                var edge = Int32(start)
                var goingForward = forward
                var guardRail = 0

                while !used[key(edge, forward: goingForward)], guardRail < 10_000 {
                    guardRail += 1
                    used[key(edge, forward: goingForward)] = true
                    let e = graph.edges[Int(edge)]
                    let points = goingForward ? e.points : e.points.reversed().map { $0 }
                    ring.append(contentsOf: points.dropLast())
                    boundary.append(edge)

                    let arrived = goingForward ? e.to : e.from
                    let entries = fan[Int(arrived)]
                    guard let incoming = entries.firstIndex(where: {
                        $0.edge == edge && ($0.edge != edge || true)
                    }) else { break }
                    // The edge we came in on, seen from this end, is the one
                    // whose own entry at this node is this edge. With a pair
                    // of parallel edges between the same two nodes that is
                    // ambiguous; taking the first is harmless, because both
                    // sides get walked in the end.
                    let next = entries[(incoming + entries.count - 1) % entries.count]
                    let nextEdge = next.edge
                    let nextE = graph.edges[Int(nextEdge)]
                    goingForward = nextE.from == arrived
                    edge = nextEdge
                    if edge == Int32(start), goingForward == forward { break }
                }

                guard ring.count >= 3 else { continue }
                // Simplified first, and measured afterwards. The stored ring
                // is what the map fills in, so it has to be what the figures
                // count: measuring the full-precision ring and drawing a
                // simplified one would put a block's area and its picture a
                // tenth apart on the smallest blocks.
                let drawn = simplify(ring + [ring[0]], tolerance: 1)
                let area = signedArea(of: drawn)
                // Anticlockwise is the inside of a face in this winding, and
                // the city's outside comes out clockwise and enormous.
                guard area > 300, area < largest else { continue }
                blocks.append(Block(ring: drawn,
                                    area: area,
                                    boundary: boundary,
                                    perimeter: boundary.reduce(0) { $0 + graph.edges[Int($1)].length }))
            }
        }
        return blocks
    }
}

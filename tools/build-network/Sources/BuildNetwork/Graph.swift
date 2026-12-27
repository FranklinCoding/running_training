import Foundation

/// An edge: one run of a way between two junctions.
///
/// A matched route is a list of these, so they are the unit everything else
/// is counted in. Splitting at junctions is what makes a route "connected"
/// mean something: two edges follow each other only if they share an end.
struct Edge {
    var from: Int32
    var to: Int32
    /// Including both ends, so the geometry can be drawn on its own.
    var points: [Point]
    var kind: WayKind
    var nameID: Int32
    var isBridge: Bool
    var length: Double
    /// The straight-line bearing of the whole edge, folded to a half turn.
    var axis: Double
}

struct Graph {
    var coordinates: [Point] = []
    var edges: [Edge] = []
    /// Edge ids leaving each node, both directions, so walking the graph
    /// never needs a search.
    var outgoing: [[Int32]] = []
    var names: [String] = []

    /// Turns ways into junction-to-junction edges.
    ///
    /// A node is a junction if two or more kept ways touch it, or if it is
    /// the end of a way. Everything between junctions is geometry.
    static func build(ways: [Way], nodes: [Int64: Point]) -> Graph {
        // How many ways touch each node.
        var touched: [Int64: Int32] = [:]
        touched.reserveCapacity(nodes.count)
        for way in ways {
            var seen = Set<Int64>()
            for node in way.nodes where seen.insert(node).inserted {
                touched[node, default: 0] += 1
            }
            // The ends are junctions even when nothing else meets them, so a
            // dead-end street is one edge rather than a hanging fragment.
            if let first = way.nodes.first { touched[first, default: 0] += 1 }
            if let last = way.nodes.last { touched[last, default: 0] += 1 }
        }

        // Built into loose arrays rather than into a Graph, because the
        // helper below has to append to them while `add` is also appending:
        // Swift calls that a conflict on one value, and it is right to.
        var coordinates: [Point] = []
        var outgoing: [[Int32]] = []
        var edges: [Edge] = []
        var names: [String] = []
        var index: [Int64: Int32] = [:]
        var nameIDs: [String: Int32] = [:]
        coordinates.reserveCapacity(touched.count / 2)

        func node(_ osmID: Int64) -> Int32? {
            if let known = index[osmID] { return known }
            guard let point = nodes[osmID] else { return nil }
            let id = Int32(coordinates.count)
            coordinates.append(point)
            outgoing.append([])
            index[osmID] = id
            return id
        }

        func nameID(_ name: String?) -> Int32 {
            guard let name, !name.isEmpty else { return -1 }
            if let known = nameIDs[name] { return known }
            let id = Int32(names.count)
            names.append(name)
            nameIDs[name] = id
            return id
        }

        func add(run: [Int64], way: Way, name: Int32) {
            guard let first = node(run[0]), let last = node(run[run.count - 1]), first != last else { return }
            let points = run.compactMap { nodes[$0] }
            guard points.count == run.count else { return }
            let metres = length(of: points)
            // Nothing shorter than a stride is worth being an edge of its own.
            guard metres > 1 else { return }
            let id = Int32(edges.count)
            edges.append(Edge(from: first, to: last, points: points, kind: way.kind,
                              nameID: name, isBridge: way.isBridge, length: metres,
                              axis: axis(points[0], points[points.count - 1])))
            outgoing[Int(first)].append(id)
            outgoing[Int(last)].append(id)
        }

        for way in ways {
            let name = nameID(way.name)
            var run: [Int64] = []
            for osmID in way.nodes {
                guard nodes[osmID] != nil else {
                    // A node outside the city's box. The way leaves and may
                    // come back; break the run rather than draw a straight
                    // line across the gap.
                    if run.count >= 2 { add(run: run, way: way, name: name) }
                    run = []
                    continue
                }
                run.append(osmID)
                if run.count >= 2, (touched[osmID] ?? 0) >= 2, osmID != run[0] {
                    add(run: run, way: way, name: name)
                    run = [osmID]
                }
            }
            if run.count >= 2 { add(run: run, way: way, name: name) }
        }

        var graph = Graph()
        graph.coordinates = coordinates
        graph.outgoing = outgoing
        graph.edges = edges
        graph.names = names
        return graph
    }

    /// The other end of an edge from a node.
    func other(_ edge: Int32, from node: Int32) -> Int32 {
        let e = edges[Int(edge)]
        return e.from == node ? e.to : e.from
    }
}

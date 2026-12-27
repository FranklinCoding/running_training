import Foundation

/// Joins edges that only meet each other.
///
/// OpenStreetMap splits a way wherever a mapper happened to split it, and the
/// extract splits it again at its own boundary, so one block of sidewalk can
/// arrive as five pieces in a row. The graph builder makes a junction at each
/// of those joins because two ways touch there — but a node where exactly two
/// edges meet, of the same kind and the same name, is not a junction. It is
/// the middle of a street.
///
/// Worth doing for its own sake: a matched route reads better as "Bergen
/// Street" than as five anonymous fragments, and the shortest-path search has
/// a fifth as many nodes to get through. It is also most of why the file is
/// small enough to ship — each edge costs twenty-odd bytes of table whatever
/// its length.
enum Merge {
    static func chains(in graph: Graph) -> Graph {
        var gone = [Bool](repeating: false, count: graph.edges.count)
        var merged: [Edge] = []
        merged.reserveCapacity(graph.edges.count / 2)

        // Nodes where exactly two edges meet.
        var pass = [Bool](repeating: false, count: graph.coordinates.count)
        for (index, edges) in graph.outgoing.enumerated() {
            guard edges.count == 2 else { continue }
            let a = graph.edges[Int(edges[0])], b = graph.edges[Int(edges[1])]
            // Same sort of way, same name, same side of a bridge.
            pass[index] = a.kind == b.kind && a.nameID == b.nameID && a.isBridge == b.isBridge
        }

        for start in graph.edges.indices where !gone[start] {
            var points = graph.edges[start].points
            var from = graph.edges[start].from
            var to = graph.edges[start].to
            gone[start] = true
            let template = graph.edges[start]

            // Walk forward from the far end, then backward from the near one.
            var extending = true
            while extending, pass[Int(to)] {
                extending = false
                for next in graph.outgoing[Int(to)] where !gone[Int(next)] {
                    let e = graph.edges[Int(next)]
                    let continuing = e.from == to ? e.points : e.points.reversed().map { $0 }
                    // A chain that comes back on itself is a loop; stop.
                    let far = graph.other(next, from: to)
                    if far == from { break }
                    points.append(contentsOf: continuing.dropFirst())
                    gone[Int(next)] = true
                    to = far
                    extending = true
                    break
                }
            }
            extending = true
            while extending, pass[Int(from)] {
                extending = false
                for next in graph.outgoing[Int(from)] where !gone[Int(next)] {
                    let e = graph.edges[Int(next)]
                    let leading = e.to == from ? e.points : e.points.reversed().map { $0 }
                    let far = graph.other(next, from: from)
                    if far == to { break }
                    points.insert(contentsOf: leading.dropLast(), at: 0)
                    gone[Int(next)] = true
                    from = far
                    extending = true
                    break
                }
            }

            // The shape is only ever drawn and measured against, and a fix is
            // good to several metres at best, so a metre of slack on the
            // geometry costs nothing and saves a great deal of file.
            let shape = simplify(points, tolerance: 1.0)
            merged.append(Edge(from: from, to: to, points: shape, kind: template.kind,
                               nameID: template.nameID, isBridge: template.isBridge,
                               length: length(of: shape),
                               axis: axis(shape[0], shape[shape.count - 1])))
        }

        // Nodes that nothing uses any more go, so the node table shrinks too.
        var used = [Bool](repeating: false, count: graph.coordinates.count)
        for edge in merged { used[Int(edge.from)] = true; used[Int(edge.to)] = true }
        var renumbered = [Int32](repeating: -1, count: graph.coordinates.count)
        var coordinates: [Point] = []
        for index in graph.coordinates.indices where used[index] {
            renumbered[index] = Int32(coordinates.count)
            coordinates.append(graph.coordinates[index])
        }

        var result = Graph()
        result.coordinates = coordinates
        result.names = graph.names
        result.outgoing = [[Int32]](repeating: [], count: coordinates.count)
        for var edge in merged {
            edge.from = renumbered[Int(edge.from)]
            edge.to = renumbered[Int(edge.to)]
            guard edge.from >= 0, edge.to >= 0 else { continue }
            let id = Int32(result.edges.count)
            result.edges.append(edge)
            result.outgoing[Int(edge.from)].append(id)
            result.outgoing[Int(edge.to)].append(id)
        }
        return result
    }
}

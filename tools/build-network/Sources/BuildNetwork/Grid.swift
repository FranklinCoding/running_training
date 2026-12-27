import Foundation

/// A flat grid of cells over the city, each holding the edges that pass
/// through it. Finding the edges near a point is then a look at nine cells
/// rather than a search of two million.
struct Grid {
    /// 100 m cells. Small enough that nine of them is a small list, big
    /// enough that a long edge is not in hundreds of them.
    static let cellMetres = 100.0

    private(set) var cells: [Int64: [Int32]] = [:]

    init(edges: [Edge]) {
        for (index, edge) in edges.enumerated() {
            var seen = Set<Int64>()
            // Every cell the edge's own points fall in, plus the cells
            // between them, so a long straight edge is not missed in the
            // middle.
            for step in 1..<max(2, edge.points.count) {
                let a = edge.points[step - 1]
                let b = edge.points[min(step, edge.points.count - 1)]
                let steps = max(1, Int(distance(a, b) / (Self.cellMetres / 2)))
                for t in 0...steps {
                    let fraction = Double(t) / Double(steps)
                    let (ax, ay) = a.metres, (bx, by) = b.metres
                    let key = Self.key(x: ax + (bx - ax) * fraction, y: ay + (by - ay) * fraction)
                    if seen.insert(key).inserted { cells[key, default: []].append(Int32(index)) }
                }
            }
        }
    }

    static func key(x: Double, y: Double) -> Int64 {
        let cx = Int64((x / cellMetres).rounded(.down))
        let cy = Int64((y / cellMetres).rounded(.down))
        return cx &* 1_000_003 &+ cy
    }

    /// Every edge in the cells within `radius` of a point.
    func near(_ point: Point, radius: Double) -> [Int32] {
        let (x, y) = point.metres
        let reach = Int(ceil(radius / Self.cellMetres))
        var found = Set<Int32>()
        for dx in -reach...reach {
            for dy in -reach...reach {
                let key = Self.key(x: x + Double(dx) * Self.cellMetres,
                                   y: y + Double(dy) * Self.cellMetres)
                if let list = cells[key] { found.formUnion(list) }
            }
        }
        return Array(found)
    }
}

/// Which street stretch each walkable edge belongs to.
///
/// This is what makes walking round a block work. A block is bounded by four
/// stretches of street. Walking round it means walking the sidewalk on the
/// block's own side of each — never the far sidewalk, and never the roadway.
/// If a stretch counted as covered only when its own centreline was walked,
/// nobody on foot would ever close a block; if the two sidewalks counted
/// separately, going round once would read as half.
///
/// So each sidewalk and crossing is given the stretch of street it serves,
/// and a stretch is covered when the roadway or either of its sidewalks is.
enum Parentage {
    /// A sidewalk sits within this of its street's centreline. Sixty feet of
    /// right of way puts it thirty from the middle; a hundred, fifty.
    static let reach = 55.0
    /// And runs within this angle of it.
    static let sameDirection = 30.0 * .pi / 180

    /// Where along its street a sidewalk runs, as a fraction of the street's
    /// length. Without this a street's coverage has to be guessed from its
    /// sidewalks' own fractions, and since a sidewalk is cut into pieces at
    /// every crossing, each piece is only ever a fraction of one — so walking
    /// the whole way round a block reads as seven eighths of the way round.
    /// Directed: `from` is where the sidewalk's own first point falls along
    /// the street and `to` is where its last one does, so `from` may be the
    /// larger of the two. A sidewalk mapped in the opposite direction from
    /// its street is common and means nothing, but losing the direction
    /// means a half-walked sidewalk is put back on the street at the wrong
    /// half — which is exactly what made walking a block over four days read
    /// as three quarters of the way round.
    struct Span {
        var parent: Int32
        var from: Double
        var to: Double
    }

    static func assign(graph: Graph) -> [Span] {
        let roads = graph.edges.enumerated().filter { $0.element.kind.isRoad }
        var roadEdges = [Edge]()
        var roadIDs = [Int32]()
        for (index, edge) in roads { roadEdges.append(edge); roadIDs.append(Int32(index)) }
        let grid = Grid(edges: roadEdges)

        var parent = [Span](repeating: Span(parent: -1, from: 0, to: 0), count: graph.edges.count)
        for (index, edge) in graph.edges.enumerated() {
            if edge.kind.isRoad { parent[index] = Span(parent: Int32(index), from: 0, to: 1); continue }
            guard edge.kind == .sidewalk || edge.kind == .crossing else { continue }
            // Judged from the middle of the edge, so a sidewalk that bends
            // round a corner is placed by where most of it is.
            let middle = edge.points[edge.points.count / 2]
            var best: (id: Int32, gap: Double)?
            for candidate in grid.near(middle, radius: reach) {
                let road = roadEdges[Int(candidate)]
                // A crossing runs across its street, not along it, so the
                // angle test is the wrong test for one.
                if edge.kind == .sidewalk,
                   axisDifference(edge.axis, road.axis) > sameDirection { continue }
                var gap = Double.greatestFiniteMagnitude
                for step in 1..<road.points.count {
                    gap = min(gap, project(middle, onto: road.points[step - 1], road.points[step]).distance)
                }
                guard gap <= reach else { continue }
                // A named street beats an unnamed service road at the same
                // distance: a sidewalk belongs to the street it is named for.
                let score = gap - (road.nameID >= 0 && road.nameID == edge.nameID ? 20 : 0)
                if best == nil || score < best!.gap { best = (roadIDs[Int(candidate)], score) }
            }
            guard let best else { continue }
            // Where its two ends fall along the street, so its coverage can be
            // put back onto the street rather than guessed at.
            let road = graph.edges[Int(best.id)]
            parent[index] = Span(parent: best.id,
                                 from: alongness(of: edge.points[0], on: road),
                                 to: alongness(of: edge.points[edge.points.count - 1], on: road))
        }
        return parent
    }

    /// How far along a road a point falls, as a fraction from 0 to 1.
    private static func alongness(of point: Point, on road: Edge) -> Double {
        var travelled = 0.0
        var best = Double.greatestFiniteMagnitude
        var bestAlong = 0.0
        for step in 1..<road.points.count {
            let (gap, along) = project(point, onto: road.points[step - 1], road.points[step])
            if gap < best { best = gap; bestAlong = travelled + along }
            travelled += distance(road.points[step - 1], road.points[step])
        }
        return travelled > 0 ? min(1, max(0, bestAlong / travelled)) : 0
    }
}

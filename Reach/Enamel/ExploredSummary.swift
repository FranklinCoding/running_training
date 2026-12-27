import Foundation
import ReachCore
import SwiftData

/// Everything the Enamel screens say about where you have been, counted
/// from the stored cells and nothing else.
///
/// Boroughs, neighbourhoods and the share of the city are not in here.
/// They need the city's own boundaries, which `Geography` holds and
/// `ExploredProgress` counts against; this is the part that needs no map at
/// all, and the two are built together in one pass over the store.
struct ExploredSummary: Equatable {
    var hexagons = 0
    /// The day the history starts.
    var firstDay: Date?
    /// Days on which at least one new hexagon was reached.
    var daysWithNewGround = 0
    /// The day with the most new ground, and how much.
    var bestDay: Day?
    /// The most recent day new ground was reached, and how much of it.
    var latest: Day?

    struct Day: Equatable {
        var date: Date
        var hexagons: Int
    }

    /// Where the walking is, as a coordinate box. The map opens here when
    /// there are no drawable lines yet — a store from an older version, or
    /// fixes too far apart to join — so it still opens where you have
    /// been rather than on a guess at the middle of the city.
    var centre: GeoCoordinate?
    var spanDegrees: Double = 0

    var squareMetres: Double { Double(hexagons) * H3.averageArea() }

    /// True once there is anything at all to show.
    var hasWalked: Bool { hexagons > 0 }

    /// Counted from the cells as they are stored. One pass, so opening the
    /// app with a year of history is one fetch and one walk through it.
    static func build(from cells: [ExploredCell],
                      calendar: Calendar = .autoupdatingCurrent) -> ExploredSummary {
        var summary = ExploredSummary()
        summary.hexagons = cells.count
        guard !cells.isEmpty else { return summary }

        var perDay: [Date: Int] = [:]
        var earliest = Date.distantFuture
        for cell in cells {
            let day = calendar.startOfDay(for: cell.firstVisited)
            perDay[day, default: 0] += 1
            if cell.firstVisited < earliest { earliest = cell.firstVisited }
        }
        summary.firstDay = earliest
        summary.daysWithNewGround = perDay.count
        if let best = perDay.max(by: { $0.value < $1.value }) {
            summary.bestDay = Day(date: best.key, hexagons: best.value)
        }
        if let last = perDay.keys.max() {
            summary.latest = Day(date: last, hexagons: perDay[last] ?? 0)
        }

        var west = Double.greatestFiniteMagnitude, east = -Double.greatestFiniteMagnitude
        var south = Double.greatestFiniteMagnitude, north = -Double.greatestFiniteMagnitude
        for cell in cells {
            guard let point = H3.center(of: cell.cell) else { continue }
            west = min(west, point.longitude); east = max(east, point.longitude)
            south = min(south, point.latitude); north = max(north, point.latitude)
        }
        if east >= west, north >= south {
            summary.centre = GeoCoordinate(latitude: (south + north) / 2,
                                           longitude: (west + east) / 2)
            summary.spanDegrees = max(north - south, east - west)
        }
        return summary
    }

    /// Reads the cells straight out of a store.
    @MainActor
    static func build(from context: ModelContext) -> ExploredSummary {
        let cells = (try? context.fetch(FetchDescriptor<ExploredCell>())) ?? []
        return build(from: cells)
    }

    /// The summary and the borough figures from one pass over the store.
    ///
    /// Together, because they read the same rows: with a year of history
    /// that is a few hundred thousand of them, and fetching twice to count
    /// twice would double the only expensive thing the screens do.
    @MainActor
    static func buildWithProgress(from context: ModelContext,
                                  geography: Geography?,
                                  calendar: Calendar = .autoupdatingCurrent)
    -> (summary: ExploredSummary, progress: ExploredProgress?) {
        let cells = (try? context.fetch(FetchDescriptor<ExploredCell>())) ?? []
        let summary = build(from: cells, calendar: calendar)
        guard let geography else { return (summary, nil) }
        let visited = cells.map {
            ExploredProgress.VisitedCell(cell: $0.cell, firstVisited: $0.firstVisited)
        }
        return (summary, ExploredProgress(cells: visited, geography: geography, calendar: calendar))
    }

    /// Every explored cell, for the borough page's drawing.
    @MainActor
    static func cells(from context: ModelContext) -> [H3Cell] {
        ((try? context.fetch(FetchDescriptor<ExploredCell>())) ?? []).map(\.cell)
    }
}

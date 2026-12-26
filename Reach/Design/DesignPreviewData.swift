#if DEBUG
import Foundation
import Observation
import MapKit
import ReachCore
import SwiftData

/// Everything the three directions draw, read out of the test store.
///
/// Nothing here is invented: every number comes from cells that the real
/// filter, tracer and store wrote while test mode played a preset.
@Observable
@MainActor
final class DesignPreviewData {
    struct Discovery: Equatable {
        /// Where it happened. Provisional until Stage 3; see `PreviewGeography`.
        var neighborhood: String
        var boroughID: String
        var boroughName: String
        var date: Date
        /// New hexagons on that day.
        var hexagons: Int
    }

    /// True once the store has been read, so views that have to wait for
    /// the data know when to stop waiting.
    private(set) var isLoaded = false
    private(set) var boroughs: [PreviewGeography.BoroughProgress] = []
    private(set) var totalCells = 0
    private(set) var latest: Discovery?
    /// The day the history starts, for "since" lines.
    private(set) var firstDay: Date?
    /// Cell centres per borough, for drawing a borough as a printed figure
    /// rather than as map tiles.
    private(set) var centresByBorough: [String: [GeoCoordinate]] = [:]
    /// The cells themselves, for drawing their real hexagon outlines.
    private(set) var cellsByBorough: [String: [H3Cell]] = [:]
    /// The most recently reached ground, in the order it was reached, so it
    /// can be painted back in along the path for a look at the animation.
    private(set) var replayCells: [H3Cell] = []
    /// Everything else, which is already on the map when it opens.
    private(set) var restCells: [H3Cell] = []
    /// The walked route, broken wherever the recording has a hole in it.
    private(set) var routes: [RouteLine] = []
    /// The route of the most recent stretch, held back for the replay.
    private(set) var replayRoutes: [RouteLine] = []
    private(set) var restRoutes: [RouteLine] = []
    /// Per borough, for the drawing on the borough page.
    private(set) var routesByBorough: [String: [RouteLine]] = [:]

    var squareMetres: Double {
        Double(totalCells) * H3.averageArea()
    }

    /// The whole city, for the map screen.
    var cityFraction: Double {
        let total = PreviewGeography.boroughs.reduce(0) { $0 + $1.hexagonTotal }
        guard total > 0 else { return 0 }
        return Double(totalCells) / Double(total)
    }

    func borough(_ id: String) -> PreviewGeography.BoroughProgress? {
        boroughs.first { $0.id == id }
    }

    /// The borough with the most explored cells, so the preview opens on one
    /// that has something in it. Nothing walked anywhere means no answer,
    /// not the first name on the list: the page then opens the chooser
    /// rather than putting someone in Manhattan who has never been.
    var busiestBorough: PreviewGeography.BoroughProgress? {
        boroughs.filter { $0.hexagons > 0 }.max { $0.hexagons < $1.hexagons }
    }

    func reload(from context: ModelContext, now: Date = Date()) {
        let rows = (try? context.fetch(FetchDescriptor<ExploredCell>())) ?? []
        totalCells = rows.count
        boroughs = PreviewGeography.progress(
            for: rows.map { PreviewGeography.VisitedCell(cell: $0.cell, firstVisited: $0.firstVisited) },
            asOf: now)
        firstDay = rows.map(\.firstVisited).min()

        var centres: [String: [GeoCoordinate]] = [:]
        var cells: [String: [H3Cell]] = [:]
        for row in rows {
            guard let centre = H3.center(of: row.cell) else { continue }
            let id = PreviewGeography.borough(at: centre).id
            centres[id, default: []].append(centre)
            cells[id, default: []].append(row.cell)
        }
        centresByBorough = centres
        cellsByBorough = cells

        // The last day out, or failing that the last stretch of new ground,
        // so there is always enough of it to watch.
        let ordered = rows.sorted { $0.firstVisited < $1.firstVisited }
        let lastDay = ordered.last.map { TestPreset.calendar.startOfDay(for: $0.firstVisited) }
        var recent = ordered.filter { row in
            lastDay.map { TestPreset.calendar.startOfDay(for: row.firstVisited) == $0 } ?? false
        }
        if recent.count < 20 { recent = Array(ordered.suffix(60)) }
        let recentIDs = Set(recent.map(\.cellID))
        replayCells = recent.map(\.cell)
        restCells = ordered.filter { !recentIDs.contains($0.cellID) }.map(\.cell)

        loadRoutes(from: context, replayFrom: recent.map(\.firstVisited).min())
        isLoaded = true

        guard let newest = rows.max(by: { $0.firstVisited < $1.firstVisited }) else {
            latest = nil
            return
        }
        let calendar = TestPreset.calendar
        let day = calendar.startOfDay(for: newest.firstVisited)
        let sameDay = rows.filter { calendar.startOfDay(for: $0.firstVisited) == day }.count
        let centre = H3.center(of: newest.cell)
        let area = centre.flatMap { PreviewGeography.neighborhood(at: $0) }
        let borough = centre.map { PreviewGeography.borough(at: $0) }
        latest = Discovery(neighborhood: area?.name ?? borough?.name ?? "Somewhere",
                           boroughID: borough?.id ?? "",
                           boroughName: borough?.name ?? "",
                           date: newest.firstVisited,
                           hexagons: sameDay)
    }

    /// Reads the raw fixes back out of the store and turns them into
    /// drawable lines. The fixes are the record of where you actually were;
    /// the hexagons are only how they are counted.
    private func loadRoutes(from context: ModelContext, replayFrom: Date?) {
        let batches = (try? context.fetch(
            FetchDescriptor<PointBatch>(sortBy: [SortDescriptor(\.start)]))) ?? []
        var all: [RouteLine] = []
        var held: [RouteLine] = []
        var rest: [RouteLine] = []
        var byBorough: [String: [RouteLine]] = [:]
        for batch in batches {
            let lines = RouteBuilder.lines(from: batch.samples())
            all.append(contentsOf: lines)
            if let replayFrom, batch.end >= replayFrom {
                held.append(contentsOf: lines)
            } else {
                rest.append(contentsOf: lines)
            }
            for line in lines {
                guard let first = line.points.first else { continue }
                let centre = first.coordinate
                let id = PreviewGeography.borough(at: GeoCoordinate(latitude: centre.latitude,
                                                                    longitude: centre.longitude)).id
                byBorough[id, default: []].append(line)
            }
        }
        routes = all
        replayRoutes = held
        restRoutes = rest
        routesByBorough = byBorough
    }
}

extension DesignPreviewData.Discovery {
    /// "this morning", "yesterday", "on 3 March" — short and dry.
    func when(relativeTo now: Date = Date()) -> String {
        let calendar = TestPreset.calendar
        if calendar.isDateInToday(date) {
            let hour = calendar.component(.hour, from: date)
            switch hour {
            case 0..<5: return "overnight"
            case 5..<12: return "this morning"
            case 12..<17: return "this afternoon"
            default: return "this evening"
            }
        }
        if calendar.isDateInYesterday(date) { return "yesterday" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        if days < 7 { return "\(days) days ago" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}
#endif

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
        /// Where it happened, by the city's own 2020 boundaries.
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
    /// The map's own figures, handed in by whoever has them — the app
    /// knows what the map is showing, and this harness does not snap
    /// anything itself. Empty until it is given some.
    var mapProgress: MapProgress? {
        didSet { boroughs = mapProgress?.boroughs ?? [] }
    }
    private(set) var boroughs: [MapProgress.Borough] = []
    /// The whole thing, including the city share and ground off the map.
    private(set) var progress: ExploredProgress?
    private(set) var totalCells = 0
    private(set) var latest: Discovery?
    /// The day the history starts, for "since" lines.
    private(set) var firstDay: Date?
    /// Cell centres per borough, for drawing a borough as a printed figure
    /// rather than as map tiles.
    private(set) var centresByBorough: [String: [GeoCoordinate]] = [:]
    /// The cells themselves, for drawing their real hexagon outlines.
    private(set) var cellsByBorough: [String: [H3Cell]] = [:]
    /// Every cell this data holds, in the order it was reached. The map is
    /// built from this rather than from whatever coverage the app happens
    /// to have open, so one preview draws one dataset throughout.
    private(set) var allCells: [H3Cell] = []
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

    /// One real outing: the last time you went out, start to finish, with
    /// its own numbers. Not "everything saved near the end", which is a
    /// storage question and can be several days of walking.
    struct Walk {
        var routes: [RouteLine] = []
        var cells: [H3Cell] = []
        var metres: Double = 0
        var start: Date = .distantPast
        var end: Date = .distantPast
    }
    private(set) var lastWalk = Walk()

    /// Days on which at least one new hexagon was reached, the best of
    /// them, and how many boroughs have been stood in. All counted from
    /// the stored cells, never estimated.
    private(set) var daysWithNewGround = 0
    private(set) var bestDay: (date: Date, hexagons: Int)?
    var boroughsTouched: Int { boroughs.filter { $0.openedSquareMetres > 0 }.count }

    /// The same figures the shipping screens take, so the preview draws
    /// the app's own screens rather than copies of them.
    var summary: ExploredSummary {
        var summary = ExploredSummary()
        summary.hexagons = totalCells
        summary.firstDay = firstDay
        summary.daysWithNewGround = daysWithNewGround
        summary.bestDay = bestDay.map { .init(date: $0.date, hexagons: $0.hexagons) }
        summary.latest = latest.map { .init(date: $0.date, hexagons: $0.hexagons) }
        return summary
    }

    var squareMetres: Double {
        Double(totalCells) * H3.averageArea()
    }

    /// The whole city, for the map screen.
    var cityFraction: Double { mapProgress?.fraction ?? 0 }

    func borough(_ id: String) -> MapProgress.Borough? {
        boroughs.first { $0.id == id }
    }

    /// The borough with the most explored cells, so the preview opens on one
    /// that has something in it. Nothing walked anywhere means no answer,
    /// not the first name on the list: the page then opens the chooser
    /// rather than putting someone in Manhattan who has never been.
    var busiestBorough: MapProgress.Borough? {
        boroughs.filter { $0.openedSquareMetres > 0 }
            .max { $0.openedSquareMetres < $1.openedSquareMetres }
    }

    /// A brand new install, without having to empty the test database:
    /// the screens are asked to draw nothing explored.
    func clear() {
        totalCells = 0
        progress = CityGeography.shared.map { ExploredProgress(cells: [], geography: $0) }
        firstDay = nil
        latest = nil
        centresByBorough = [:]
        cellsByBorough = [:]
        allCells = []
        replayCells = []
        restCells = []
        routes = []
        replayRoutes = []
        restRoutes = []
        routesByBorough = [:]
        lastWalk = Walk()
        daysWithNewGround = 0
        bestDay = nil

        isLoaded = true
    }

    func reload(from context: ModelContext, now: Date = Date()) {
        let rows = (try? context.fetch(FetchDescriptor<ExploredCell>())) ?? []
        totalCells = rows.count
        progress = CityGeography.shared.map { geography in
            ExploredProgress(cells: rows.map {
                ExploredProgress.VisitedCell(cell: $0.cell, firstVisited: $0.firstVisited)
            }, geography: geography, asOf: now)
        }
        firstDay = rows.map(\.firstVisited).min()

        var centres: [String: [GeoCoordinate]] = [:]
        var cells: [String: [H3Cell]] = [:]
        for row in rows {
            guard let centre = H3.center(of: row.cell),
                  let id = CityGeography.shared?.borough(of: row.cell)?.id else { continue }
            centres[id, default: []].append(centre)
            cells[id, default: []].append(row.cell)
        }
        centresByBorough = centres
        cellsByBorough = cells

        // The last day out, or failing that the last stretch of new ground,
        // so there is always enough of it to watch.
        let ordered = rows.sorted { $0.firstVisited < $1.firstVisited }
        allCells = ordered.map(\.cell)
        let lastDay = ordered.last.map { TestPreset.calendar.startOfDay(for: $0.firstVisited) }
        var recent = ordered.filter { row in
            lastDay.map { TestPreset.calendar.startOfDay(for: row.firstVisited) == $0 } ?? false
        }
        if recent.count < 20 { recent = Array(ordered.suffix(60)) }
        let recentIDs = Set(recent.map(\.cellID))
        replayCells = recent.map(\.cell)
        restCells = ordered.filter { !recentIDs.contains($0.cellID) }.map(\.cell)

        loadRoutes(from: context, replayFrom: recent.map(\.firstVisited).min())

        var perDay: [Date: Int] = [:]
        for row in rows {
            perDay[TestPreset.calendar.startOfDay(for: row.firstVisited), default: 0] += 1
        }
        daysWithNewGround = perDay.count
        bestDay = perDay.max { $0.value < $1.value }.map { (date: $0.key, hexagons: $0.value) }
        isLoaded = true

        guard let newest = rows.max(by: { $0.firstVisited < $1.firstVisited }) else {
            latest = nil
            return
        }
        let calendar = TestPreset.calendar
        let day = calendar.startOfDay(for: newest.firstVisited)
        let sameDay = rows.filter { calendar.startOfDay(for: $0.firstVisited) == day }.count
        let area = CityGeography.shared?.area(of: newest.cell)
        let borough = CityGeography.shared?.borough(of: newest.cell)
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
        // Every fix in time order first, then split once. Building the
        // lines batch by batch put a break at every seam, so a walk saved
        // across two batches showed a gap it never had.
        let outings = RouteBuilder.outings(from: RouteBuilder.samples(from: batches))

        var all: [RouteLine] = []
        var held: [RouteLine] = []
        var rest: [RouteLine] = []
        var byBorough: [String: [RouteLine]] = [:]
        for outing in outings {
            let lines = RouteBuilder.lines(from: outing)
            all.append(contentsOf: lines)
            let reached = Date(timeIntervalSince1970: outing.last?.timestamp ?? 0)
            if let replayFrom, reached >= replayFrom {
                held.append(contentsOf: lines)
            } else {
                rest.append(contentsOf: lines)
            }
            for line in lines {
                guard let first = line.points.first else { continue }
                let centre = first.coordinate
                guard let cell = H3.cell(at: GeoCoordinate(latitude: centre.latitude,
                                                           longitude: centre.longitude)),
                      let id = CityGeography.shared?.borough(of: cell)?.id else { continue }
                byBorough[id, default: []].append(line)
            }
        }
        routes = all
        replayRoutes = held
        restRoutes = rest
        routesByBorough = byBorough
        lastWalk = Self.walk(from: outings.last ?? [])
    }

    /// One outing, measured by the same tracer the app records with, so the
    /// hexagons quoted beside it are the hexagons it actually touched.
    private static func walk(from outing: [LocationSample]) -> Walk {
        guard outing.count >= 2 else { return Walk() }
        var tracer = CoverageTracer()
        var cells: [H3Cell] = []
        var seen = Set<H3Cell>()
        for sample in outing {
            for touch in tracer.add(sample) where seen.insert(touch.cell).inserted {
                cells.append(touch.cell)
            }
        }
        var metres = 0.0
        var previous: LocationSample?
        for sample in outing {
            defer { previous = sample }
            guard let last = previous else { continue }
            let step = Geo.distance(last.coordinate, sample.coordinate)
            // The same legs the tracer would join, so the distance quoted
            // belongs to the line that is drawn.
            if sample.timestamp - last.timestamp <= RouteBuilder.rules.maxGap,
               step <= RouteBuilder.rules.maxJump {
                metres += step
            }
        }
        return Walk(routes: RouteBuilder.lines(from: outing), cells: cells, metres: metres,
                    start: Date(timeIntervalSince1970: outing.first?.timestamp ?? 0),
                    end: Date(timeIntervalSince1970: outing.last?.timestamp ?? 0))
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

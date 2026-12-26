#if DEBUG
import MapKit
import SwiftUI
import ReachCore

/// Which explored layer the map is drawing. Hexagons remain the counting
/// system underneath both: nothing here changes what is recorded or stored,
/// only what is shown.
enum MapStyle: String, CaseIterable, Identifiable, Sendable {
    /// A. Colour comes back. A pale veil over the whole city with smooth
    /// holes where you have been, so the real map shows through in full
    /// colour exactly there.
    case veil
    /// B. Painted streets. A soft green ribbon along the roads you walked.
    case ribbon

    var id: String { rawValue }

    var name: String {
        switch self {
        case .veil: return "Colour comes back"
        case .ribbon: return "Painted streets"
        }
    }
}

// MARK: - The walked route

/// One unbroken run of fixes. A new line is started wherever the recording
/// has a hole in it — a tunnel, a subway ride, a phone in a drawer — so the
/// ribbon never draws a street you did not walk.
struct RouteLine {
    var points: [MKMapPoint]
    /// Media-time at which each point starts to appear, for the paint-in.
    /// Empty when the line was already on the map when it opened.
    var times: [CFTimeInterval] = []
    var bounds: MKMapRect

    var isAnimating: Bool { !times.isEmpty }
}

enum RouteBuilder {
    /// The ribbon is drawn along exactly the segments the tracer counted
    /// cells along: same accuracy limit, same rule about what is too long a
    /// gap in time or space to join. So the drawing can never claim ground
    /// the count did not, and the holes in the recording — a tunnel, the
    /// subway, a dead phone — are holes in the drawing too.
    static let rules = CoverageTracer.Configuration()
    /// Vertices closer together than this add nothing to the shape. This
    /// thins the line; it never changes which stretches are drawn.
    static let keepMetres: Double = 4
    /// The quiet between one outing and the next. Longer than the tracer's
    /// gap, which only asks whether two fixes can be joined by a straight
    /// line; this asks whether you went out twice.
    static let betweenOutings: TimeInterval = 20 * 60

    /// Every fix in the store, in time order, whatever batch it was saved
    /// in. Batches are a storage detail: a walk that happens to straddle
    /// two of them is one walk, and splitting on the seam would draw a gap
    /// across the street where there was none.
    static func samples(from batches: [PointBatch]) -> [LocationSample] {
        batches.flatMap { $0.samples() }.sorted { $0.timestamp < $1.timestamp }
    }

    /// The fixes grouped into outings: times you went out. Each outing is
    /// everything between two long quiets, with the tracer's own rules
    /// still deciding where a line may be drawn inside it.
    static func outings(from samples: [LocationSample],
                        rules: CoverageTracer.Configuration = RouteBuilder.rules) -> [[LocationSample]] {
        var outings: [[LocationSample]] = []
        var current: [LocationSample] = []
        for sample in samples {
            if let last = current.last, sample.timestamp - last.timestamp > betweenOutings {
                if current.count >= 2 { outings.append(current) }
                current = []
            }
            current.append(sample)
        }
        if current.count >= 2 { outings.append(current) }
        return outings
    }

    static func lines(from samples: [LocationSample],
                      rules: CoverageTracer.Configuration = RouteBuilder.rules) -> [RouteLine] {
        var lines: [RouteLine] = []
        var current: [MKMapPoint] = []
        var previous: LocationSample?
        var lastDrawn: LocationSample?

        func close() {
            if current.count >= 2 { lines.append(RouteLine(points: current, bounds: bounds(of: current))) }
            current = []
        }

        func add(_ sample: LocationSample) {
            current.append(MKMapPoint(CLLocationCoordinate2D(latitude: sample.latitude,
                                                             longitude: sample.longitude)))
            lastDrawn = sample
        }

        for sample in samples {
            guard sample.horizontalAccuracy >= 0,
                  sample.horizontalAccuracy <= rules.maxHorizontalAccuracy else { continue }
            if let last = previous {
                let seconds = sample.timestamp - last.timestamp
                let metres = Geo.distance(last.coordinate, sample.coordinate)
                if seconds > rules.maxGap || metres > rules.maxJump {
                    close()
                    add(sample)
                    previous = sample
                    continue
                }
            }
            if current.isEmpty {
                add(sample)
            } else if let lastDrawn,
                      Geo.distance(lastDrawn.coordinate, sample.coordinate) >= keepMetres {
                add(sample)
            }
            previous = sample
        }
        close()
        return lines
    }

    /// Worked out from the points directly. Growing a rectangle by union
    /// does not do it: a rectangle with no width or height counts as empty,
    /// and an empty rectangle intersects nothing, so every line would be
    /// skipped as off-screen.
    static func bounds(of points: [MKMapPoint]) -> MKMapRect {
        guard let first = points.first else { return .null }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in points.dropFirst() {
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        return MKMapRect(x: minX, y: minY,
                         width: max(maxX - minX, 1), height: max(maxY - minY, 1))
    }
}

// MARK: - The overlay

/// Everything the soft layer can draw: the counted cells for the veil, the
/// walked lines for the ribbon.
final class SoftOverlay: NSObject, MKOverlay {
    let coordinate = CLLocationCoordinate2D(latitude: 40.7128, longitude: -73.9560)
    let boundingMapRect = MKMapRect.world

    let hexes: HexOverlay
    private(set) var lines: [RouteLine] = []
    private var animatingUntil: CFTimeInterval?

    /// Lines bucketed by position, so a tile only has to look at the ones
    /// near it. Without this every tile walks every line in the city, which
    /// MapKit will not wait for: it abandons the tile and draws nothing.
    private var buckets: [Int: [Int]] = [:]
    /// Map points to a bucket. About 2 km across at New York's latitude.
    private static let bucketSize: Double = 16_384

    /// The walked route as round marks along it, spaced closely enough to
    /// read as one continuous ribbon, with every repeat left out.
    ///
    /// Three things forced this shape. A year of commuting walks the same
    /// streets hundreds of times, and the ribbon says where you have been,
    /// not how often. Stroking the raw lines asks Core Graphics to work out
    /// the outline of a wide round-jointed stroke over fifty thousand
    /// points, which it will not finish: it abandons the tile and draws
    /// nothing at all. And marks can be bucketed by position, so a tile
    /// only pays for the ground it shows.
    private var markBuckets: [Int: [MKMapPoint]] = [:]
    private var coarseBuckets: [Int: [MKMapPoint]] = [:]
    private(set) var markCount = 0
    /// How far apart marks are placed, in metres: one brush radius, so
    /// neighbours overlap into a continuous band and no more are made than
    /// the band needs. Finer than this and a tile has tens of thousands of
    /// overlapping circles to union, which is slow out of all proportion to
    /// what it adds.
    static let markSpacing: Double = 11
    /// A second, sparser set for zooms where the band is held at its
    /// minimum width anyway. Far-out tiles cover the most ground, so they
    /// are the ones that must not pay for detail nobody can see.
    static let coarseSpacing: Double = 34

    private func rebuildMarks() {
        let metre = MKMapPointsPerMeterAtLatitude(coordinate.latitude)
        let spacing = Self.markSpacing * metre
        let coarse = Self.coarseSpacing * metre
        var placed = Set<Int64>()
        var placedCoarse = Set<Int64>()
        var buckets: [Int: [MKMapPoint]] = [:]
        var coarseBucketsBuilt: [Int: [MKMapPoint]] = [:]
        var count = 0

        func place(_ point: MKMapPoint) {
            let cx = Int64((point.x / coarse).rounded()), cy = Int64((point.y / coarse).rounded())
            if placedCoarse.insert(cx &* 73_856_093 &+ cy &* 19_349_663).inserted {
                coarseBucketsBuilt[Self.bucket(for: point), default: []].append(point)
            }
            let gx = Int64((point.x / spacing).rounded()), gy = Int64((point.y / spacing).rounded())
            guard placed.insert(gx &* 73_856_093 &+ gy &* 19_349_663).inserted else { return }
            buckets[Self.bucket(for: point), default: []].append(point)
            count += 1
        }

        for line in lines where !line.isAnimating {
            var previous: MKMapPoint?
            for point in line.points {
                defer { previous = point }
                guard let last = previous else {
                    place(point)
                    continue
                }
                // Along the segment, not just at its ends: fixes can be
                // fifty metres apart and the band must not have gaps.
                let dx = point.x - last.x, dy = point.y - last.y
                let length = (dx * dx + dy * dy).squareRoot()
                let steps = max(1, Int((length / spacing).rounded(.up)))
                for step in 1...steps {
                    let t = Double(step) / Double(steps)
                    place(MKMapPoint(x: last.x + dx * t, y: last.y + dy * t))
                }
            }
        }
        markBuckets = buckets
        coarseBuckets = coarseBucketsBuilt
        markCount = count
    }

    private static func bucket(for point: MKMapPoint) -> Int {
        Int(point.x / bucketSize) &* 73_856_093 &+ Int(point.y / bucketSize) &* 19_349_663
    }

    /// The marks inside a rectangle, at the detail asked for.
    func marks(in rect: MKMapRect, coarse: Bool = false) -> [MKMapPoint] {
        let source = coarse ? coarseBuckets : markBuckets
        let lowX = Int(rect.minX / Self.bucketSize), highX = Int(rect.maxX / Self.bucketSize)
        let lowY = Int(rect.minY / Self.bucketSize), highY = Int(rect.maxY / Self.bucketSize)
        guard lowX <= highX, lowY <= highY else { return [] }
        var found: [MKMapPoint] = []
        for x in lowX...highX {
            for y in lowY...highY {
                for mark in source[x &* 73_856_093 &+ y &* 19_349_663] ?? []
                where rect.contains(mark) {
                    found.append(mark)
                }
            }
        }
        return found
    }

    init(hexes: HexOverlay, lines: [RouteLine] = []) {
        self.hexes = hexes
        self.lines = lines
        super.init()
        index(from: 0)
        rebuildMarks()
    }

    private func index(from start: Int) {
        for position in start..<lines.count {
            let bounds = lines[position].bounds
            let lowX = Int(bounds.minX / Self.bucketSize), highX = Int(bounds.maxX / Self.bucketSize)
            let lowY = Int(bounds.minY / Self.bucketSize), highY = Int(bounds.maxY / Self.bucketSize)
            for x in lowX...highX {
                for y in lowY...highY {
                    buckets[x &* 73_856_093 &+ y &* 19_349_663, default: []].append(position)
                }
            }
        }
    }

    /// The lines that could touch a rectangle.
    func lines(in rect: MKMapRect) -> [RouteLine] {
        let lowX = Int(rect.minX / Self.bucketSize), highX = Int(rect.maxX / Self.bucketSize)
        let lowY = Int(rect.minY / Self.bucketSize), highY = Int(rect.maxY / Self.bucketSize)
        guard lowX <= highX, lowY <= highY else { return [] }
        var seen = Set<Int>()
        var found: [RouteLine] = []
        for x in lowX...highX {
            for y in lowY...highY {
                for position in buckets[x &* 73_856_093 &+ y &* 19_349_663] ?? [] where seen.insert(position).inserted {
                    if lines[position].bounds.intersects(rect) { found.append(lines[position]) }
                }
            }
        }
        return found
    }

    /// Adds walked lines. With a duration, the ribbon draws itself along the
    /// path at a steady pace instead of appearing whole.
    func add(_ newLines: [RouteLine], over duration: TimeInterval = 0) {
        guard !newLines.isEmpty else { return }
        guard duration > 0 else {
            let start = lines.count
            lines.append(contentsOf: newLines)
            index(from: start)
            rebuildMarks()
            return
        }
        let start = CACurrentMediaTime()
        let total = max(1, newLines.reduce(0) { $0 + $1.points.count })
        var drawn = 0
        for var line in newLines {
            line.times = line.points.indices.map { index in
                start + duration * Double(drawn + index) / Double(total)
            }
            drawn += line.points.count
            lines.append(line)
            index(from: lines.count - 1)
        }
        animatingUntil = start + duration + 0.3
    }

    var isAnimating: Bool {
        if hexes.isPainting { return true }
        guard let until = animatingUntil else { return false }
        if CACurrentMediaTime() < until { return true }
        animatingUntil = nil
        // What was being drawn has settled: fold it into the cached marks.
        rebuildMarks()
        return false
    }
}

// MARK: - Paint

struct SoftPaint {
    /// The veil laid over everything you have not been.
    var veil: UIColor
    /// The ribbon drawn along what you have.
    var ribbon: UIColor
    /// Ground reached while you are watching.
    var fresh: UIColor
    /// A line around the edge of ground you have been, for the veil.
    /// Without it, a hole in a pale veil over a pale city is invisible from
    /// any distance, and one short walk cannot be found at all.
    var rim: UIColor

    static let day = SoftPaint(veil: UIColor(hex: 0xD2D8D7).withAlphaComponent(0.46),
                               ribbon: UIColor(hex: 0x14694F).withAlphaComponent(0.42),
                               fresh: UIColor(hex: 0xF2B705).withAlphaComponent(0.85),
                               rim: UIColor(hex: 0x0E4A38))
    static let night = SoftPaint(veil: UIColor(hex: 0x05090B).withAlphaComponent(0.46),
                                 ribbon: UIColor(hex: 0x2FA97E).withAlphaComponent(0.42),
                                 fresh: UIColor(hex: 0xF2B705).withAlphaComponent(0.85),
                                 rim: UIColor(hex: 0x5FE3B0))
}

// MARK: - The renderer

/// Draws the explored layer as a soft shape rather than as hexagons.
///
/// Everything here is plain transparency: a colour drawn with an alpha, and
/// for the veil a hole erased out of the overlay's own layer. No Core
/// Graphics blend mode is applied against the map, which is the thing that
/// cannot work: MapKit composites an overlay's whole layer over the city, so
/// a blend mode inside a renderer blends against the other overlays and not
/// against the streets.
final class SoftCoverageRenderer: MKOverlayRenderer {
    private let style: MapStyle
    private let paint: SoftPaint

    /// The smallest a walk is allowed to be drawn, in screen points. Without
    /// it, one short walk is a fraction of a pixel wide at city zoom and
    /// cannot be seen at all. It widens a line; it never lengthens one.
    private static let minimumBrushPoints: Double = 1.6
    /// The radius of a circle through one cell's corners, in metres, worked
    /// out from the cell area rather than guessed.
    static let cellRadiusMetres = (2 * H3.averageArea() / (3 * 3.0.squareRoot())).squareRoot()
    /// The circle that fits inside a cell, which is also half the distance
    /// between neighbouring centres. Brush marks never go below this, or the
    /// shape breaks into the honeycomb of dots this layer exists to remove.
    static let cellInradiusMetres = cellRadiusMetres * 3.0.squareRoot() / 2
    /// Half the ribbon's width on the ground: a street and its pavements,
    /// well inside the hexagon that was counted.
    static let ribbonHalfWidthMetres: Double = 11

    init(overlay: MKOverlay, style: MapStyle, paint: SoftPaint) {
        self.style = style
        self.paint = paint
        super.init(overlay: overlay)
        // The paint's transparency belongs to the layer, not to each mark.
        // Drawn mark by mark, every overlap would darken the one under it;
        // and keeping each mark opaque is what lets them be filled in
        // batches instead of unioned into one enormous path, which is the
        // difference between a map that pans and one that does not.
        var alpha: CGFloat = 1
        switch style {
        case .veil: paint.veil.getRed(nil, green: nil, blue: nil, alpha: &alpha)
        case .ribbon: paint.ribbon.getRed(nil, green: nil, blue: nil, alpha: &alpha)
        }
        self.alpha = alpha
    }

    /// Map points to this renderer's own coordinates, worked out from two
    /// known points rather than assumed.
    private func mapToRenderer() -> CGAffineTransform {
        let origin = point(for: MKMapPoint(x: 0, y: 0))
        let unit = point(for: MKMapPoint(x: 1, y: 1))
        return CGAffineTransform(a: unit.x - origin.x, b: 0, c: 0, d: unit.y - origin.y,
                                 tx: origin.x, ty: origin.y)
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let overlay = overlay as? SoftOverlay else { return }
        let unit = 1 / Double(zoomScale)          // map points per screen point
        let latitude = MKMapPoint(x: mapRect.midX, y: mapRect.midY).coordinate.latitude
        let metre = MKMapPointsPerMeterAtLatitude(latitude)

        // How wide the paint is.
        //
        // The veil opens a hole the size of the cell that was counted. The
        // ribbon is a line along a street, so it is sized on screen like
        // one — but never wider than the ground a pass through a cell
        // accounts for, so it cannot claim more than was counted, and never
        // thinner than a hair, so one short walk can still be seen from
        // across the city.
        let inradius = Self.cellInradiusMetres * metre
        let brush: Double
        switch style {
        case .veil:
            // The cell's circumscribed circle, not its inscribed one.
            // Neighbouring cells are 49.8 m apart, so circles of the inner
            // radius only touch, leaving diamonds of veil between them —
            // and the rim then traces every cell instead of the edge of
            // where you have been, which is the honeycomb all over again.
            brush = max(Self.cellRadiusMetres * metre, Self.minimumBrushPoints * unit)
        case .ribbon:
            // Half a street wide on the ground, and no more: at a full
            // hexagon across, a year of walking the same few blocks fills
            // in as one solid mass instead of reading as streets.
            brush = max(min(Self.ribbonHalfWidthMetres * metre, 3.5 * unit),
                        Self.minimumBrushPoints * unit)
        }
        let feather = min(max(brush * 0.45, 1.2 * unit), 7 * unit)

        let padded = mapRect.insetBy(dx: -(brush + feather) * 2, dy: -(brush + feather) * 2)
        let now = CACurrentMediaTime()
        let wet = overlay.isAnimating
            ? self.shape(of: overlay, in: padded, brush: brush, now: now, freshOnly: true) : nil
        // The settled ribbon is one cached path; the veil's marks are only
        // the cells in this tile, which the overlay already indexes.
        let shape: Shape
        switch style {
        case .veil: shape = self.shape(of: overlay, in: padded, brush: brush, now: now, freshOnly: false)
        case .ribbon: shape = self.shape(of: overlay, in: padded, brush: brush, now: now, freshOnly: false)
        }

        switch style {
        case .veil:
            // The veil covers the lot, and the shape is erased out of it, so
            // the city's own colour comes back exactly where you have been.
            // The erasing happens inside this overlay's own layer; nothing
            // is blended against the map.
            context.setFillColor(paint.veil.withAlphaComponent(1).cgColor)
            context.fill(rect(for: mapRect))
            // A line around the edge of the opening, drawn before the
            // opening is made, so only the boundary is tinted and the
            // ground inside stays the city's own colour. It is what makes
            // a single walk findable from across the city.
            //
            // It has to sit outside the soft edge of the opening, or the
            // erasing takes the rim with it and nothing is left to see.
            //
            // There is always some of it, because the veil was made light
            // enough that the unexplored city keeps its colour — and the
            // lighter the veil, the less the opening alone can say. The
            // edge carries what the fill no longer does.
            //
            // It grows as the cells shrink. Close in, a thin edge reads as
            // a drawn boundary; far out, where the opening is a few points
            // across, the edge is the only thing that makes one walk
            // visible from the other side of the city.
            let tooSmall = 3.5 * unit
            let rimStrength = max(0.3, min(1, (tooSmall - brush) / tooSmall))
            let rimRadius = brush + feather * 0.9
                + max(1.3 * unit, feather * 0.6) * rimStrength
            paint(shape, in: context, colour: paint.rim, brush: rimRadius)
            if let wet { paint(wet, in: context, colour: paint.rim, brush: rimRadius) }
            context.setBlendMode(.clear)
            erase(shape, in: context, brush: brush, feather: feather)
            if let wet { erase(wet, in: context, brush: brush, feather: feather) }
            context.setBlendMode(.normal)
            // Fresh ground gets a wash of yellow in the hole it just opened.
            if let wet { lay(wet, in: context, colour: paint.fresh, brush: brush * 0.9, feather: feather) }
        case .ribbon:
            lay(shape, in: context, colour: paint.ribbon, brush: brush, feather: feather)
            if let wet { lay(wet, in: context, colour: paint.fresh, brush: brush, feather: feather) }
        }
    }

    // MARK: The shape

    /// What to draw, in the renderer's own coordinates: round marks for the
    /// counted cells, or the lines actually walked.
    private struct Shape {
        var marks: [CGPoint] = []
        var lines: [[CGPoint]] = []
        /// A path built once and reused, for the parts that never change.
        var ready: CGPath?
        var isEmpty: Bool { marks.isEmpty && lines.isEmpty && (ready?.isEmpty ?? true) }

        init(marks: [CGPoint] = [], lines: [[CGPoint]] = []) {
            self.marks = marks
            self.lines = lines
        }

        init(ready: CGPath?, growing: [[CGPoint]]) {
            self.ready = ready
            self.lines = growing
        }
    }

    private func shape(of overlay: SoftOverlay, in padded: MKMapRect, brush: Double,
                       now: CFTimeInterval, freshOnly: Bool) -> Shape {
        var shape = Shape()
        switch style {
        case .veil:
            for hex in overlay.hexes.hexes(in: padded) {
                if hex.paintedAt > 0 {
                    let progress = (now - hex.paintedAt) / HexOverlay.paintDuration
                    if progress <= 0 { continue }
                    if progress < 1 {
                        if freshOnly { shape.marks.append(point(for: MKMapPoint(x: hex.bounds.midX, y: hex.bounds.midY))) }
                        continue
                    }
                }
                if freshOnly { continue }
                shape.marks.append(point(for: MKMapPoint(x: hex.bounds.midX, y: hex.bounds.midY)))
            }
        case .ribbon:
            let transform = mapToRenderer()
            let step = max(0.7 / Double(transform.a), 1)
            if !freshOnly {
                let metre = MKMapPointsPerMeterAtLatitude(
                    MKMapPoint(x: padded.midX, y: padded.midY).coordinate.latitude)
                if brush * 1.5 >= SoftOverlay.markSpacing * metre {
                    // Wide enough that the round marks overlap into one
                    // band, and cheap: they are already made and bucketed.
                    // The sparser set once the band is wide enough to hide
                    // the gaps between them.
                    let coarse = brush >= SoftOverlay.coarseSpacing * metre
                    for mark in overlay.marks(in: padded, coarse: coarse) {
                        shape.marks.append(CGPoint(x: mark.x * Double(transform.a) + Double(transform.tx),
                                                   y: mark.y * Double(transform.d) + Double(transform.ty)))
                    }
                } else {
                    // Close in, the line is thinner than the gap between
                    // marks, so the lines themselves are drawn. Only a few
                    // are in view this far in, so it costs little.
                    for line in overlay.lines(in: padded) where !line.isAnimating {
                        let thinned = thin(line.points, by: step, with: transform)
                        if thinned.count >= 2 { shape.lines.append(thinned) }
                    }
                }
            }
            // Anything still arriving is drawn line by line, because it
            // changes with every frame.
            guard overlay.isAnimating else { break }
            for line in overlay.lines(in: padded) where line.isAnimating {
                var reached = 0
                while reached < line.times.count, line.times[reached] <= now { reached += 1 }
                guard reached >= 2 else { continue }
                var points = Array(line.points[0..<reached])
                if freshOnly { points = Array(points.suffix(12)) }
                let thinned = thin(points, by: step, with: transform)
                if thinned.count >= 2 { shape.lines.append(thinned) }
            }
        }
        return shape
    }

    /// Points in the renderer's coordinates, with anything closer together
    /// than `step` left out. Pure arithmetic: calling `point(for:)` tens of
    /// thousands of times per tile is itself too slow.
    private func thin(_ points: [MKMapPoint], by step: Double,
                      with transform: CGAffineTransform) -> [CGPoint] {
        var kept: [CGPoint] = []
        kept.reserveCapacity(min(points.count, 512))
        var lastX = 0.0, lastY = 0.0
        for (index, point) in points.enumerated() {
            let x = point.x * Double(transform.a) + Double(transform.tx)
            let y = point.y * Double(transform.d) + Double(transform.ty)
            if index > 0, index < points.count - 1,
               abs(x - lastX) < step, abs(y - lastY) < step { continue }
            kept.append(CGPoint(x: x, y: y))
            lastX = x
            lastY = y
        }
        return kept
    }

    /// One number standing for a stretch of ground, so a stretch already
    /// drawn can be recognised. Both ends are snapped to a grid and the
    /// pair is put in a fixed order, so walking a street the other way
    /// counts as the same stretch.
    private func segmentKey(_ a: CGPoint, _ b: CGPoint, grid: Double) -> Int64 {
        var ax = Int64((Double(a.x) / grid).rounded()), ay = Int64((Double(a.y) / grid).rounded())
        var bx = Int64((Double(b.x) / grid).rounded()), by = Int64((Double(b.y) / grid).rounded())
        if (bx, by) < (ax, ay) { swap(&ax, &bx); swap(&ay, &by) }
        var key: Int64 = 1_469_598_103
        for part in [ax, ay, bx, by] { key = (key &* 1_099_511_628_211) ^ part }
        return key
    }

    private func path(of shape: Shape, brush: Double) -> CGPath {
        let path = CGMutablePath()
        if let ready = shape.ready { path.addPath(ready) }
        for mark in shape.marks {
            path.addEllipse(in: CGRect(x: mark.x - brush, y: mark.y - brush,
                                       width: brush * 2, height: brush * 2))
        }
        for line in shape.lines {
            path.addLines(between: line)
        }
        return path
    }

    // MARK: Drawing

    /// Lays colour down over the map: one soft ring and one solid core,
    /// inside a transparency layer so the two do not darken each other where
    /// they overlap. The layer's own alpha is the paint's.
    private func lay(_ shape: Shape, in context: CGContext, colour: UIColor,
                     brush: Double, feather: Double) {
        guard !shape.isEmpty else { return }
        // Two opaque coats, the outer one paler: a soft edge without the
        // overlaps of a translucent one piling up on each other.
        paint(shape, in: context, colour: colour.withAlphaComponent(1).mixed(with: .white, 0.45),
              brush: brush + feather)
        paint(shape, in: context, colour: colour.withAlphaComponent(1), brush: brush)
    }

    /// Fills the shape in batches. One path holding thousands of
    /// overlapping circles takes Core Graphics far longer to union than the
    /// same circles take to draw a few hundred at a time.
    private func paint(_ shape: Shape, in context: CGContext, colour: UIColor, brush: Double) {
        context.saveGState()
        context.setFillColor(colour.cgColor)
        context.setStrokeColor(colour.cgColor)
        context.setLineWidth(brush * 2)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        var batch = CGMutablePath()
        var inBatch = 0
        func flush() {
            guard inBatch > 0 else { return }
            context.addPath(batch)
            context.fillPath()
            batch = CGMutablePath()
            inBatch = 0
        }
        for mark in shape.marks {
            batch.addEllipse(in: CGRect(x: mark.x - brush, y: mark.y - brush,
                                        width: brush * 2, height: brush * 2))
            inBatch += 1
            if inBatch >= 256 { flush() }
        }
        flush()

        if !shape.lines.isEmpty || shape.ready != nil {
            let path = CGMutablePath()
            if let ready = shape.ready { path.addPath(ready) }
            for line in shape.lines { path.addLines(between: line) }
            context.addPath(path)
            context.strokePath()
        }
        context.restoreGState()
    }

    /// Takes the shape back out of whatever has already been drawn in this
    /// layer, softly: a partial ring first, then a clean core.
    private func erase(_ shape: Shape, in context: CGContext, brush: Double, feather: Double) {
        guard !shape.isEmpty else { return }
        // Batched, like laying colour, and for the same reason: one path
        // holding every cell in a tile takes Core Graphics seconds to work
        // out, and MapKit abandons a tile that slow without a word. At
        // whole-city zoom that was the whole veil, missing.
        for (extra, strength) in [(feather * 0.9, 0.45), (0, 1.0)] {
            paint(shape, in: context, colour: UIColor(white: 0, alpha: strength),
                  brush: brush + extra)
        }
    }
}

extension UIColor {
    /// A step towards another colour, for a paler outer coat.
    func mixed(with other: UIColor, _ amount: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 + (r2 - r1) * amount, green: g1 + (g2 - g1) * amount,
                       blue: b1 + (b2 - b1) * amount, alpha: a1)
    }
}
#endif

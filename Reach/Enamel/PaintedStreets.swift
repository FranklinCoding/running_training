import MapKit
import SwiftUI
import ReachCore

// Painted streets: a green line along the roads you walked, edged in cream
// the way lettering on an enamel sign is.
//
// Stage 2 built two of these and A, "colour comes back", lost: a veil over
// the city with holes where you had been. It is gone. Its problem is worth
// keeping a note of, because it will come up again: A said what it said by
// contrast with its own veil, so making the veil light enough for the city
// to keep its colour was the same act as making the walks hard to see.
//
// Hexagons remain the counting system underneath. Nothing here changes what
// is recorded or stored, only what is drawn.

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
    /// One line through a list of coordinates, for a route that was
    /// worked out rather than recorded. There are no timestamps to split
    /// on and no accuracy to judge: a guessed route is one continuous
    /// stretch or it is nothing.
    static func line(through points: [GeoCoordinate]) -> RouteLine? {
        guard points.count > 1 else { return nil }
        let mapPoints = points.map {
            MKMapPoint(CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude))
        }
        var bounds = MKMapRect(origin: mapPoints[0], size: MKMapSize(width: 0, height: 0))
        for point in mapPoints.dropFirst() {
            bounds = bounds.union(MKMapRect(origin: point, size: MKMapSize(width: 0, height: 0)))
        }
        return RouteLine(points: mapPoints, bounds: bounds)
    }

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

/// One stretch of walked street, kept once however many times it was
/// walked, with an identity of its own.
///
/// The identity matters: a stretch sits in every bucket its bounds touch,
/// so a tile spanning two buckets meets some of them twice and has to
/// recognise the repeat. It used to be recognised by point count and first
/// x-coordinate, which two different stretches can share — and when they
/// did, the second was silently dropped and a street went missing from the
/// map. A number handed out once each cannot collide.
struct WalkedStroke {
    let id: Int
    let points: [MKMapPoint]
}

/// The walked lines the map paints, indexed so a tile only pays for the
/// ground it shows.
///
/// MapKit draws overlay tiles on its own background threads while the app
/// adds new walking on the main one, so every piece of mutable state here
/// sits behind a lock, exactly as `HexOverlay` does. Nothing is handed out
/// by reference that is mutated afterwards: the accessors copy what they
/// return while they hold the lock, and `RouteLine` and `WalkedStroke` are
/// values.
final class SoftOverlay: NSObject, MKOverlay, @unchecked Sendable {
    let coordinate = CLLocationCoordinate2D(latitude: 40.7128, longitude: -73.9560)
    let boundingMapRect = MKMapRect.world

    private let lock = NSLock()

    /// Everything below is guarded by `lock`. The unlocked helpers that
    /// touch it are named `locked…` and must only be called with it held.
    private var storedLines: [RouteLine] = []
    private var animatingUntil: CFTimeInterval?
    /// Where the lines currently painting themselves in start. Settling
    /// folds in from here, so a year already reduced is not reduced again
    /// just because something new finished arriving.
    private var animatingFrom = 0

    /// Lines bucketed by position, so a tile only has to look at the ones
    /// near it. Without this every tile walks every line in the city, which
    /// MapKit will not wait for: it abandons the tile and draws nothing.
    private var buckets: [Int: [Int]] = [:]
    /// Map points to a bucket. About 2 km across at New York's latitude.
    private static let bucketSize: Double = 16_384

    /// The walked route reduced to the stretches of street it covers, each
    /// kept once however many times it was walked, and bucketed by position.
    ///
    /// The ribbon is a stroked line, because a line is what a walked street
    /// is and anything built out of separate marks beads at some zoom. What
    /// makes stroking affordable is this: a year of commuting walks the same
    /// streets hundreds of times, and the ribbon says where you have been,
    /// not how often, so each stretch is stroked once. Without it Core
    /// Graphics is asked for the outline of a wide round-jointed stroke over
    /// fifty thousand points, which it does not finish — MapKit abandons the
    /// tile and draws nothing at all.
    private var strokeBuckets: [Int: [WalkedStroke]] = [:]
    private var coarseStrokeBuckets: [Int: [WalkedStroke]] = [:]
    private var storedStrokePointCount = 0
    /// Handed out one per stretch, never reused. See `WalkedStroke`.
    private var nextStrokeID = 0
    /// How finely a stretch is identified, in metres. Two passes along the
    /// same street land in the same cell of this grid and are drawn once.
    /// About half a street wide: fine enough to keep two sides of an avenue
    /// apart, coarse enough that GPS wobble does not make a new stretch of
    /// every pass.
    static let strokeGrid: Double = 12
    /// A second, coarser reduction for zooms where the line is held at its
    /// thinnest anyway. Far-out tiles cover the most ground, so they are the
    /// ones that must not pay for detail nobody can see.
    static let coarseStrokeGrid: Double = 38

    /// How much of `storedLines` has already been reduced into the buckets.
    /// Walking with a year of history behind you must not mean reducing
    /// that year again every few seconds, so new lines are folded in and
    /// the rest is left alone.
    private var reducedThrough = 0
    private var seenFine = Set<Int64>()
    private var seenCoarse = Set<Int64>()

    init(lines: [RouteLine] = []) {
        super.init()
        lock.withLock {
            storedLines = lines
            lockedIndex(from: 0)
            lockedRebuildStrokes()
        }
    }

    // MARK: - What the map asks for

    /// The settled stretches inside a rectangle, at the detail asked for.
    func strokes(in rect: MKMapRect, coarse: Bool = false) -> [WalkedStroke] {
        lock.withLock {
            let source = coarse ? coarseStrokeBuckets : strokeBuckets
            var seen = Set<Int>()
            var found: [WalkedStroke] = []
            Self.eachBucket(of: source, touching: rect) { bucket in
                for stroke in bucket where seen.insert(stroke.id).inserted {
                    found.append(stroke)
                }
            }
            return found
        }
    }

    /// Hands over the buckets a rectangle could touch.
    ///
    /// Two ways round, and which is cheaper depends on the rectangle. A
    /// tile asks about a few buckets, so walking the grid is the cheap way.
    /// But the whole world is 16,384 buckets across — a quarter of a
    /// billion of them — and the map asks for exactly that when it is
    /// zoomed all the way out. Past the point where the grid is bigger
    /// than the number of buckets that exist, going through the ones that
    /// do is the cheap way instead.
    private static func eachBucket<Value>(of source: [Int: [Value]],
                                          touching rect: MKMapRect,
                                          _ body: ([Value]) -> Void) {
        guard !source.isEmpty else { return }
        let lowX = Int((rect.minX / bucketSize).rounded(.down))
        let highX = Int((rect.maxX / bucketSize).rounded(.down))
        let lowY = Int((rect.minY / bucketSize).rounded(.down))
        let highY = Int((rect.maxY / bucketSize).rounded(.down))
        guard lowX <= highX, lowY <= highY else { return }
        let across = (highX - lowX + 1).multipliedReportingOverflow(by: highY - lowY + 1)
        if across.overflow || across.partialValue > source.count {
            for bucket in source.values { body(bucket) }
            return
        }
        for x in lowX...highX {
            for y in lowY...highY {
                if let bucket = source[bucketKey(x, y)] { body(bucket) }
            }
        }
    }

    /// The lines that could touch a rectangle.
    func lines(in rect: MKMapRect) -> [RouteLine] {
        lock.withLock {
            var seen = Set<Int>()
            var found: [RouteLine] = []
            Self.eachBucket(of: buckets, touching: rect) { bucket in
                for position in bucket where seen.insert(position).inserted {
                    if storedLines[position].bounds.intersects(rect) {
                        found.append(storedLines[position])
                    }
                }
            }
            return found
        }
    }

    /// Everything walked, as one rectangle. Built from the lines' own
    /// bounds rather than by union, because `MKMapRect.union` with a
    /// zero-size rectangle gives an empty one that intersects nothing.
    var walkedRect: MKMapRect? {
        lock.withLock {
            guard !storedLines.isEmpty else { return nil }
            var minX = Double.greatestFiniteMagnitude, minY = Double.greatestFiniteMagnitude
            var maxX = -Double.greatestFiniteMagnitude, maxY = -Double.greatestFiniteMagnitude
            for line in storedLines {
                minX = min(minX, line.bounds.minX); maxX = max(maxX, line.bounds.maxX)
                minY = min(minY, line.bounds.minY); maxY = max(maxY, line.bounds.maxY)
            }
            guard maxX > minX, maxY > minY else { return nil }
            return MKMapRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
    }

    /// Whether the map has anything at all to draw. A new user's overlay is
    /// empty, and an overlay that draws nothing on its first pass is one
    /// MapKit may never ask again — see `WalkedRoutes`.
    var isEmpty: Bool { lock.withLock { storedLines.isEmpty } }

    var lineCount: Int { lock.withLock { storedLines.count } }

    var strokePointCount: Int { lock.withLock { storedStrokePointCount } }

    /// Every stretch held, whatever part of the city it is in. Not used in
    /// drawing — a tile asks only for what it shows — but it is what a
    /// test needs to say "and nothing went missing".
    func allStrokes(coarse: Bool = false) -> [WalkedStroke] {
        lock.withLock {
            var seen = Set<Int>()
            var found: [WalkedStroke] = []
            for bucket in (coarse ? coarseStrokeBuckets : strokeBuckets).values {
                for stroke in bucket where seen.insert(stroke.id).inserted {
                    found.append(stroke)
                }
            }
            return found
        }
    }

    /// How many buckets hold stretches. Only for the test that proves a
    /// zoomed-all-the-way-out tile does not walk a grid of a quarter of a
    /// billion cells to find them.
    var strokeBucketCount: Int { lock.withLock { strokeBuckets.count } }

    /// Every line, copied out. For tests and for rebuilding an overlay.
    var allLines: [RouteLine] { lock.withLock { storedLines } }

    var isAnimating: Bool {
        lock.withLock {
            guard let until = animatingUntil else { return false }
            if CACurrentMediaTime() < until { return true }
            animatingUntil = nil
            // What was being drawn has settled. Clearing the times is what
            // settles it: a line with times is skipped by the reduction
            // and drawn point by point instead.
            for position in animatingFrom..<storedLines.count {
                storedLines[position].times = []
            }
            reducedThrough = min(reducedThrough, animatingFrom)
            lockedFoldInNewLines()
            return false
        }
    }

    // MARK: - Adding walking

    /// Adds walked lines. With a duration, the ribbon draws itself along the
    /// path at a steady pace instead of appearing whole.
    func add(_ newLines: [RouteLine], over duration: TimeInterval = 0) {
        guard !newLines.isEmpty else { return }
        lock.withLock {
            guard duration > 0 else {
                let start = storedLines.count
                storedLines.append(contentsOf: newLines)
                lockedIndex(from: start)
                lockedFoldInNewLines()
                return
            }
            let start = CACurrentMediaTime()
            animatingFrom = storedLines.count
            let total = max(1, newLines.reduce(0) { $0 + $1.points.count })
            var drawn = 0
            for var line in newLines {
                line.times = line.points.indices.map { index in
                    start + duration * Double(drawn + index) / Double(total)
                }
                drawn += line.points.count
                storedLines.append(line)
                lockedIndex(from: storedLines.count - 1)
            }
            animatingUntil = start + duration + 0.3
        }
    }

    // MARK: - Indexing, all of it under the lock

    private static func bucketKey(_ x: Int, _ y: Int) -> Int {
        x &* 73_856_093 &+ y &* 19_349_663
    }

    private func lockedIndex(from start: Int) {
        for position in start..<storedLines.count {
            let bounds = storedLines[position].bounds
            let lowX = Int(bounds.minX / Self.bucketSize), highX = Int(bounds.maxX / Self.bucketSize)
            let lowY = Int(bounds.minY / Self.bucketSize), highY = Int(bounds.maxY / Self.bucketSize)
            for x in lowX...highX {
                for y in lowY...highY {
                    buckets[Self.bucketKey(x, y), default: []].append(position)
                }
            }
        }
    }

    private func lockedFoldInNewLines() {
        let metre = MKMapPointsPerMeterAtLatitude(coordinate.latitude)
        let fresh = Array(storedLines[reducedThrough...]).filter { !$0.isAnimating }
        reducedThrough = storedLines.count
        guard !fresh.isEmpty else { return }
        // Counted as stretches are made, not by walking every bucket
        // afterwards. Catching up runs every three seconds while you walk,
        // and a recount over a year of stretches each time would make the
        // work grow with the history rather than with the new walking.
        Self.reduce(fresh, grid: Self.strokeGrid * metre,
                    seen: &seenFine, nextID: &nextStrokeID,
                    points: &storedStrokePointCount, into: &strokeBuckets)
        var ignoredCount = 0
        Self.reduce(fresh, grid: Self.coarseStrokeGrid * metre,
                    seen: &seenCoarse, nextID: &nextStrokeID,
                    points: &ignoredCount, into: &coarseStrokeBuckets)
    }

    /// Starts again from nothing. Only for when the lines are replaced
    /// wholesale rather than added to.
    private func lockedRebuildStrokes() {
        strokeBuckets = [:]
        coarseStrokeBuckets = [:]
        seenFine = []
        seenCoarse = []
        reducedThrough = 0
        storedStrokePointCount = 0
        lockedFoldInNewLines()
    }

    /// Keeps each stretch of ground once, and hands back runs of real fixes
    /// rather than snapped ones — the grid decides what to keep, never where
    /// the line goes, so the ribbon still lies on the street it was walked
    /// on.
    private static func reduce(_ lines: [RouteLine], grid: Double,
                               seen: inout Set<Int64>,
                               nextID: inout Int,
                               points: inout Int,
                               into buckets: inout [Int: [WalkedStroke]]) {

        func key(_ a: MKMapPoint, _ b: MKMapPoint) -> Int64 {
            var ax = Int64((a.x / grid).rounded()), ay = Int64((a.y / grid).rounded())
            var bx = Int64((b.x / grid).rounded()), by = Int64((b.y / grid).rounded())
            // The same stretch walked the other way is the same stretch.
            if (bx, by) < (ax, ay) { swap(&ax, &bx); swap(&ay, &by) }
            var hash: Int64 = 1_469_598_103
            for part in [ax, ay, bx, by] { hash = (hash &* 1_099_511_628_211) ^ part }
            return hash
        }

        func emit(_ run: [MKMapPoint]) {
            guard run.count >= 2 else { return }
            var rect = MKMapRect(x: run[0].x, y: run[0].y, width: 0, height: 0)
            for point in run.dropFirst() {
                let minX = min(rect.minX, point.x), maxX = max(rect.maxX, point.x)
                let minY = min(rect.minY, point.y), maxY = max(rect.maxY, point.y)
                rect = MKMapRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            }
            let stroke = WalkedStroke(id: nextID, points: run)
            nextID += 1
            points += run.count
            let lowX = Int(rect.minX / bucketSize), highX = Int(rect.maxX / bucketSize)
            let lowY = Int(rect.minY / bucketSize), highY = Int(rect.maxY / bucketSize)
            for x in lowX...highX {
                for y in lowY...highY {
                    buckets[bucketKey(x, y), default: []].append(stroke)
                }
            }
        }

        // How many repeated stretches in a row it takes to end a run.
        //
        // Not one. GPS wobble makes a second pass along the same street
        // drift in and out of the same grid cell, so cutting at the first
        // repeat chops one walk into dozens of fragments — and a stroke
        // with round ends puts a bead at both ends of every one of them.
        // Carrying on through a few repeats costs a little overdraw, which
        // is invisible because the layer's transparency is its own, and
        // buys a line that is actually one line.
        let bridge = 4

        for line in lines {
            var run: [MKMapPoint] = []
            var repeats = 0
            var previous: MKMapPoint?
            for point in line.points {
                guard let last = previous else {
                    previous = point
                    run = [point]
                    continue
                }
                previous = point
                if seen.insert(key(last, point)).inserted {
                    repeats = 0
                    if run.isEmpty { run = [last] }
                    run.append(point)
                } else {
                    repeats += 1
                    if repeats >= bridge {
                        // Give back the repeated tail before letting go.
                        emit(Array(run.dropLast(repeats - 1)))
                        run = []
                        repeats = 0
                    } else if !run.isEmpty {
                        run.append(point)
                    }
                }
            }
            emit(run)
        }
    }
}

// MARK: - Paint

struct SoftPaint: Equatable {
    /// The line drawn along the streets you walked. Its alpha becomes the
    /// whole layer's, so the city still reads underneath.
    var ribbon: UIColor
    /// The edge around that line, the way lettering on an enamel sign is
    /// outlined. It is what lets the ribbon be seen over a park, where
    /// green on green would otherwise disappear.
    var edge: UIColor
    /// Ground reached while you are watching.
    var fresh: UIColor

    static let day = SoftPaint(ribbon: UIColor(hex: 0x0F5C45).withAlphaComponent(0.88),
                               edge: UIColor(hex: 0xFBF8ED),
                               fresh: UIColor(hex: 0xF2B705))
    // At night the sign is lit from behind rather than painted on: the
    // line is the bright thing and the edge is the dark keyline around
    // it. A pale edge here washes out — it sits too close in tone to the
    // green and the whole line reads as one pale smear — while a dark one
    // still separates the ribbon from a dark park, because the park is
    // nowhere near this dark.
    static let night = SoftPaint(ribbon: UIColor(hex: 0x43C495).withAlphaComponent(0.9),
                                 edge: UIColor(hex: 0x071411),
                                 fresh: UIColor(hex: 0xF2B705))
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
    private let paint: SoftPaint

    /// The thinnest the line is allowed to be drawn, in screen points.
    /// Without it, one short walk is a fraction of a pixel wide at city
    /// zoom and cannot be seen at all. It widens a line; it never
    /// lengthens one.
    private static let minimumHalfWidth: Double = 1.9
    /// The widest, in screen points. Close in the line should look like a
    /// street, not like a stripe over the block.
    private static let maximumHalfWidth: Double = 4.6
    /// Half the ribbon's width on the ground: a street and its pavements,
    /// well inside the hexagon that was counted.
    static let ribbonHalfWidthMetres: Double = 13
    /// The cream edge, in screen points either side.
    private static let edgeWidth: Double = 1.5

    init(overlay: MKOverlay, paint: SoftPaint) {
        self.paint = paint
        super.init(overlay: overlay)
        // The paint's transparency belongs to the layer, not to each
        // stroke. Stroke by stroke, every crossing would darken the one
        // under it, and a junction walked four ways would be nearly black;
        // and it is what lets the edge be laid under the whole ribbon in
        // one pass instead of being cut around each crossing.
        var alpha: CGFloat = 1
        paint.ribbon.getRed(nil, green: nil, blue: nil, alpha: &alpha)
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

        // How wide the line is: a street wide on the ground, but held
        // between a hair and a few points on screen, so it is findable from
        // across the city and still looks like a street from above it. It
        // is never wider than the ground a pass through a cell accounts
        // for, so the drawing cannot claim more than was counted.
        let half = max(min(Self.ribbonHalfWidthMetres * metre, Self.maximumHalfWidth * unit),
                       Self.minimumHalfWidth * unit)
        let edge = Self.edgeWidth * unit

        let padded = mapRect.insetBy(dx: -(half + edge) * 4, dy: -(half + edge) * 4)
        let now = CACurrentMediaTime()
        let settled = self.shape(of: overlay, in: padded, half: half, now: now, freshOnly: false)
        let wet = overlay.isAnimating
            ? self.shape(of: overlay, in: padded, half: half, now: now, freshOnly: true) : nil

        // The edge goes down first, under everything, so a crossing is a
        // crossing of ribbons and not a seam of cream cut through one.
        stroke(settled, in: context, colour: paint.edge, width: (half + edge) * 2)
        if let wet { stroke(wet, in: context, colour: paint.edge, width: (half + edge) * 2) }
        stroke(settled, in: context, colour: paint.ribbon, width: half * 2)
        if let wet { stroke(wet, in: context, colour: paint.fresh, width: half * 2) }
    }

    // MARK: The shape

    /// What to draw, in the renderer's own coordinates: runs of walked
    /// street, ready to be stroked.
    private struct Shape {
        var lines: [[CGPoint]] = []
        var isEmpty: Bool { lines.isEmpty }
    }

    private func shape(of overlay: SoftOverlay, in padded: MKMapRect, half: Double,
                       now: CFTimeInterval, freshOnly: Bool) -> Shape {
        var shape = Shape()
        let transform = mapToRenderer()
        // Vertices closer together than about two thirds of a screen point
        // cannot be told apart once drawn, and each one costs the stroke.
        let step = max(0.7 / Double(transform.a), 1)

        if !freshOnly {
            let metre = MKMapPointsPerMeterAtLatitude(
                MKMapPoint(x: padded.midX, y: padded.midY).coordinate.latitude)
            // Once the line is wider than the finer grid can tell apart,
            // the coarser reduction says the same thing for less.
            let coarse = half * 2 >= SoftOverlay.strokeGrid * metre
            for stroke in overlay.strokes(in: padded, coarse: coarse) {
                let thinned = thin(stroke.points, by: step, with: transform)
                if thinned.count >= 2 { shape.lines.append(thinned) }
            }
        }

        // Anything still arriving is drawn line by line, because it changes
        // with every frame and is not in the settled set yet.
        guard overlay.isAnimating else { return shape }
        for line in overlay.lines(in: padded) where line.isAnimating {
            var reached = 0
            while reached < line.times.count, line.times[reached] <= now { reached += 1 }
            guard reached >= 2 else { continue }
            var points = Array(line.points[0..<reached])
            if freshOnly { points = Array(points.suffix(12)) }
            let thinned = thin(points, by: step, with: transform)
            if thinned.count >= 2 { shape.lines.append(thinned) }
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

    // MARK: Drawing

    /// Strokes every run in one path, in one go.
    ///
    /// One path rather than a batch per run: a stroke is cheap where a fill
    /// of thousands of overlapping circles is not, because Core Graphics
    /// never has to union anything — and the runs have already been reduced
    /// to each stretch of street once, so there are far fewer of them than
    /// there were fixes.
    private func stroke(_ shape: Shape, in context: CGContext, colour: UIColor, width: Double) {
        guard !shape.isEmpty else { return }
        context.saveGState()
        context.setStrokeColor(colour.withAlphaComponent(1).cgColor)
        context.setLineWidth(width)
        // Round at both ends and at every turn: this is what makes a
        // corner a corner instead of a notch, and a walk that stops
        // mid-block stop in a soft end rather than a cut one.
        context.setLineCap(.round)
        context.setLineJoin(.round)
        let path = CGMutablePath()
        for line in shape.lines { path.addLines(between: line) }
        context.addPath(path)
        context.strokePath()
        context.restoreGState()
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

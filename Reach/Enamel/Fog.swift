import CoreLocation
import MapKit
import ReachCore
import SwiftUI
import UIKit
import os

/// The fog: a cool veil over everywhere you have not been, lifted where you
/// have.
///
/// The whole map is drawn in full colour by MapKit; this layer sits on top of
/// it and takes brightness away. Where you have walked, it takes none, so the
/// city underneath is exactly as bright and as coloured as the map can make
/// it — nothing is painted over it, which is why a street you have walked is
/// readable down to its name.
///
/// How the hole is cut matters more than it sounds. The obvious way — stroke
/// each street straight into the layer in `destinationOut` — compounds where
/// streets cross, so every junction comes out brighter than the streets
/// meeting there, and a soft edge turns every overlap into a bright seam. So
/// the openings are drawn into an alpha-only bitmap first, with `.lighten`,
/// which keeps the strongest value rather than adding: the union of a
/// thousand overlapping shapes, with no seams anywhere. That one bitmap is
/// then taken out of the fog in a single pass.
struct FogPaint: Equatable {
    /// The colour of the fog itself.
    var veil: UIColor
    /// The light that runs along the edge of an opening, and how much of
    /// it there is.
    var rim: UIColor = .white
    var rimStrength: Double = 0
    /// How much of it: 0 is clear, 1 would be opaque.
    var strength: Double
    /// How far the edge of an opening fades, in points on screen.
    var feather: Double

    /// Three strengths, so the difference can be looked at rather than
    /// argued about.
    enum Strength: String, CaseIterable, Identifiable {
        case light, medium, heavy
        var id: String { rawValue }

        var name: String {
            switch self {
            case .light: return "Light"
            case .medium: return "Medium"
            case .heavy: return "Heavy"
            }
        }

        /// What it reads as on the map.
        var note: String {
            switch self {
            case .light: return "A haze. Every street name still readable."
            case .medium: return "Clearly unvisited, still a map."
            case .heavy: return "Where you have been is the only bright thing."
            }
        }

        func value(dark: Bool) -> Double {
            switch self {
            // Dark mode is a little heavier than light, but only a little.
            // More fog is not the answer there and never was: dark over
            // dark is a small difference however much of it you add, and
            // past a point the city simply goes out. What separates the
            // walking from the rest in the dark is the light along the edge
            // of it — see `rimStrength`.
            case .light: return dark ? 0.36 : 0.38
            case .medium: return dark ? 0.50 : 0.56
            case .heavy: return dark ? 0.64 : 0.74
            }
        }
    }

    static func enamel(dark: Bool, strength: Strength, walkedAnything: Bool) -> FogPaint {
        // A new user has walked nothing, so the fog would be the whole city
        // at full strength — a grey rectangle, which is no invitation. It
        // starts as a haze and thickens once there is something to lift it
        // from.
        let scale = walkedAnything ? 1.0 : 0.55
        return FogPaint(
            // A deep slate, not a mid grey. The first try was a grey-blue
            // close to the map's own grey, and a third of the map's grey
            // over the map's grey is nothing at all: the fog drew perfectly
            // and could not be seen. Fog has to be darker and cooler than
            // what it covers, or it reads as a dirty screen.
            veil: dark
                ? UIColor(red: 0.03, green: 0.05, blue: 0.07, alpha: 1)
                : UIColor(red: 0.16, green: 0.22, blue: 0.30, alpha: 1),
            // A line of light where the fog gives way, strong in the dark
            // and barely there in daylight. In the dark it is what makes a
            // walked street read as walked rather than as a slightly less
            // dark part of a dark map; in daylight the map is already
            // bright inside the opening and a rim would only be a smudge.
            rim: dark
                ? UIColor(red: 0.74, green: 0.88, blue: 0.86, alpha: 1)
                : UIColor(red: 1.00, green: 1.00, blue: 0.98, alpha: 1),
            rimStrength: (dark ? 0.62 : 0.16) * scale,
            strength: strength.value(dark: dark) * scale,
            // How far the opening fades out, in screen points. In the dark
            // the glow is the point — it is what makes a walked street read
            // as walked. In daylight the map inside the opening is already
            // bright, so a wide fade only smears the edge out over the
            // buildings on either side instead of stopping at their fronts.
            feather: dark ? 9 : 5)
    }
}

/// What the fog is lifted from. Built on the main actor, then handed over as
/// a value and never touched again, so the renderer's background threads read
/// something that cannot change under them.
///
/// The previous layer learned this the hard way: a renderer reading a model
/// that the app was still appending to is a data race that Thread Sanitizer
/// catches and a user sees as a flicker. There is no lock here because there
/// is nothing to lock — a new walk makes a new `Clearing`.
final class Clearing: Sendable, Equatable {
    static func == (a: Clearing, b: Clearing) -> Bool { a === b }

    /// One opening, already in map points, with the width it opens.
    struct Shape {
        /// A polyline to stroke, or a ring to fill if `isRing`.
        var points: [MKMapPoint]
        /// Metres, end to end. Zero for a ring.
        var width: Double
        var isRing: Bool
        /// A guess rather than a street: fades much further and never opens
        /// the whole way, so it reads as "somewhere about here".
        var isSoft: Bool = false
        var bounds: MKMapRect
    }

    let shapes: [Shape]
    /// A grid of 400 m cells holding shape indices, so a tile looks at the
    /// shapes near it rather than at all of them.
    private let grid: [Int64: [Int32]]
    private static let cellSize = 400.0

    let isEmpty: Bool

    init(openings: [ExploredNetwork.Opening]) {
        var shapes: [Shape] = []
        shapes.reserveCapacity(openings.count)
        for opening in openings {
            switch opening {
            case .corridor(let points, let width), .ground(let points, let width),
                 .unsure(let points, let width):
                var soft = false
                if case .unsure = opening { soft = true }
                let mapPoints = points.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.latitude,
                                                                              longitude: $0.longitude)) }
                guard mapPoints.count >= 2 else { continue }
                shapes.append(Shape(points: mapPoints, width: width, isRing: false, isSoft: soft,
                                    bounds: Self.bounds(of: mapPoints, pad: width)))
            case .block(let ring):
                let mapPoints = ring.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.latitude,
                                                                            longitude: $0.longitude)) }
                guard mapPoints.count >= 3 else { continue }
                shapes.append(Shape(points: mapPoints, width: 0, isRing: true,
                                    bounds: Self.bounds(of: mapPoints, pad: 4)))
            }
        }
        self.shapes = shapes
        self.isEmpty = shapes.isEmpty

        var grid: [Int64: [Int32]] = [:]
        for (index, shape) in shapes.enumerated() {
            let metresPerPoint = 1 / MKMapPointsPerMeterAtLatitude(40.7)
            let cell = Self.cellSize / metresPerPoint
            let minX = Int64((shape.bounds.minX / cell).rounded(.down))
            let maxX = Int64((shape.bounds.maxX / cell).rounded(.down))
            let minY = Int64((shape.bounds.minY / cell).rounded(.down))
            let maxY = Int64((shape.bounds.maxY / cell).rounded(.down))
            // A shape spanning a huge number of cells is a bug elsewhere;
            // putting it in all of them would cost more than drawing it.
            guard (maxX - minX + 1) * (maxY - minY + 1) <= 4_096 else {
                grid[Int64.min, default: []].append(Int32(index))
                continue
            }
            for x in minX...maxX {
                for y in minY...maxY {
                    grid[x &* 1_000_003 &+ y, default: []].append(Int32(index))
                }
            }
        }
        self.grid = grid
    }

    /// The shapes that might touch a rectangle.
    func shapes(in rect: MKMapRect) -> [Shape] {
        let metresPerPoint = 1 / MKMapPointsPerMeterAtLatitude(40.7)
        let cell = Self.cellSize / metresPerPoint
        let minX = Int64((rect.minX / cell).rounded(.down))
        let maxX = Int64((rect.maxX / cell).rounded(.down))
        let minY = Int64((rect.minY / cell).rounded(.down))
        let maxY = Int64((rect.maxY / cell).rounded(.down))
        guard maxX >= minX, maxY >= minY,
              (maxX - minX + 1) * (maxY - minY + 1) <= 65_536 else {
            return shapes
        }
        var found = Set<Int32>()
        for x in minX...maxX {
            for y in minY...maxY {
                if let list = grid[x &* 1_000_003 &+ y] { found.formUnion(list) }
            }
        }
        if let everywhere = grid[Int64.min] { found.formUnion(everywhere) }
        return found.compactMap { index in
            let shape = shapes[Int(index)]
            return shape.bounds.intersects(rect) ? shape : nil
        }
    }

    static func bounds(of points: [MKMapPoint], pad metres: Double) -> MKMapRect {
        guard let first = points.first else { return .null }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in points.dropFirst() {
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        let pad = metres * MKMapPointsPerMeterAtLatitude(40.7)
        return MKMapRect(x: minX - pad, y: minY - pad,
                         width: (maxX - minX) + pad * 2, height: (maxY - minY) + pad * 2)
    }
}

/// The overlay. One for the life of the map view: replacing it throws away
/// every tile MapKit has already drawn.
final class FogOverlay: NSObject, MKOverlay, @unchecked Sendable {
    let coordinate = CLLocationCoordinate2D(latitude: 40.7128, longitude: -74.0060)
    let boundingMapRect = MKMapRect.world

    private let lock = NSLock()
    private var _clearing: Clearing
    private var _paint: FogPaint
    private var _revision = 0

    init(clearing: Clearing, paint: FogPaint) {
        _clearing = clearing
        _paint = paint
    }

    /// Goes up whenever what is drawn changes, so the map view knows to ask
    /// for a redraw rather than keep the tiles it has.
    var revision: Int { lock.withLock { _revision } }

    /// Read on MapKit's threads, written on the main one.
    var clearing: Clearing {
        get { lock.withLock { _clearing } }
        set { lock.withLock { _clearing = newValue; _revision += 1 } }
    }

    var paint: FogPaint {
        get { lock.withLock { _paint } }
        set { lock.withLock { _paint = newValue; _revision += 1 } }
    }
}

final class FogRenderer: MKOverlayRenderer {
    private let log = Logger(subsystem: "com.reach.map", category: "fog")

    private var fog: FogOverlay? { overlay as? FogOverlay }

    /// Takes the fog's strength as the layer's own transparency and throws
    /// away every tile. Called when the paint changes or new walking
    /// arrives.
    ///
    /// The whole world, not the tile in front of you: `setNeedsDisplay()`
    /// on its own refreshed some tiles and left the others in the old fog,
    /// which showed as a window cut in the middle of the map.
    func refresh() {
        guard let fog else { return }
        let wanted = CGFloat(fog.paint.strength)
        if abs(alpha - wanted) > 0.001 { alpha = wanted }
        setNeedsDisplay(.world, zoomScale: 1)
        setNeedsDisplay(.world)
    }

    override func canDraw(_ mapRect: MKMapRect, zoomScale: MKZoomScale) -> Bool {
        // Always. A tile with nothing walked in it is still fogged, and
        // MapKit stops asking a renderer whose first answer was no.
        true
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let fog else { return }
        let paint = fog.paint
        let clearing = fog.clearing
        let rect = self.rect(for: mapRect)

        guard paint.strength > 0.001 else { return }

        // How much fog there is comes from the renderer's own `alpha`, set
        // when the paint changes, and not from the fill colour. A fill with
        // alpha in it is dropped somewhere in how MapKit composites an
        // overlay layer: the same fill opaque appears, the same fill at a
        // third does nothing at all, and the renderer is called either way.
        // `alpha` is the property MapKit means for this, and it works.
        context.setFillColor(paint.veil.cgColor)

        let shapes = clearing.shapes(in: mapRect.insetBy(dx: -mapRect.width * 0.1,
                                                         dy: -mapRect.height * 0.1))
        guard !shapes.isEmpty else {
            // Nothing walked in this tile: all fog.
            context.fill(rect)
            return
        }

        // The openings, as one alpha mask.
        //
        // `zoomScale` is how many screen points one map point is, so a tile's
        // mask is its rect scaled by it. MapKit hands out tiles at a few fixed
        // zoom scales, and a mask bigger than the screen is never needed.
        let pixelWidth = Int((rect.width * CGFloat(zoomScale)).rounded(.up))
        let pixelHeight = Int((rect.height * CGFloat(zoomScale)).rounded(.up))
        guard pixelWidth > 0, pixelHeight > 0, pixelWidth <= 4_096, pixelHeight <= 4_096 else {
            context.fill(rect)
            return
        }

        // The openings are drawn into a grey bitmap of our own — black for
        // fog, white for clear — and that bitmap is then turned into the
        // fog's own alpha by hand, a byte at a time.
        //
        // The two shorter routes both failed. Erasing the fog with the mask
        // under `.destinationOut` needs the mask to carry alpha, and a grey
        // bitmap has none: every pixel counts as solid and the whole tile's
        // fog went. Clipping the fill through the mask with `clip(to:mask:)`
        // drew nothing at all, either way round. Working out the alpha here
        // leaves nothing to interpret: MapKit is handed a finished picture.
        let maskBytes = UnsafeMutablePointer<UInt8>.allocate(capacity: pixelWidth * pixelHeight)
        maskBytes.initialize(repeating: 0, count: pixelWidth * pixelHeight)
        defer { maskBytes.deallocate() }
        guard let mask = CGContext(data: maskBytes, width: pixelWidth, height: pixelHeight,
                                   bitsPerComponent: 8, bytesPerRow: pixelWidth,
                                   space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            context.fill(rect)
            return
        }

        // Map points to mask pixels.
        mask.scaleBy(x: CGFloat(zoomScale), y: CGFloat(zoomScale))
        mask.translateBy(x: -rect.minX, y: -rect.minY)
        // Keeps the lightest value rather than adding them, so two openings
        // that overlap are a union and not a pile: walking a street twice
        // opens it no wider than walking it once.
        mask.setBlendMode(.lighten)
        mask.setLineCap(.round)
        mask.setLineJoin(.round)

        let metresToPoints = MKMapPointsPerMeterAtLatitude(40.7)
        // The feather is in screen points, so it has to come back through the
        // zoom to be a width in map points — but only so far. Zoomed out to
        // the whole city one screen point is hundreds of metres, and a nine
        // point feather became half a kilometre of soft edge on either side
        // of every street: the openings ran into each other and the city
        // came out as a clear rectangle with the fog around it. Thirty
        // metres on the ground is the most it may ever be.
        let featherInMapPoints = min(paint.feather / Double(zoomScale),
                                     30 * metresToPoints)
        // And the other way: zoomed out, a street is thinner than a pixel
        // and would disappear. A walk has to stay visible at city zoom, so
        // an opening is never narrower than a point and a bit on screen.
        let thinnest = 1.3 / Double(zoomScale)

        // Weakest and widest first, then in towards a fully clear core. Each
        // ring is one stroke of one path, which is what keeps the gradient
        // smooth and seamless.
        let rings: [(inset: Double, alpha: CGFloat)] = [
            (1.00, 0.22), (0.72, 0.48), (0.44, 0.74), (0.16, 0.92), (0.0, 1.0)
        ]

        for (inset, alpha) in rings {
            // `alpha` here is how open the ring is: 1 is fully clear, which
            // in the mask is white.
            mask.setStrokeColor(UIColor(white: alpha, alpha: 1).cgColor)
            mask.setFillColor(UIColor(white: alpha, alpha: 1).cgColor)
            let extra = featherInMapPoints * inset * 2

            // Rings first: a filled block grows by the same feather.
            for shape in shapes where shape.isRing {
                let path = CGMutablePath()
                path.addLines(between: shape.points.map { CGPoint(x: $0.x, y: $0.y) })
                path.closeSubpath()
                mask.addPath(path)
                mask.fillPath()
                if extra > 0 {
                    mask.addPath(path)
                    mask.setLineWidth(extra)
                    mask.strokePath()
                }
            }

            // Then the corridors, grouped by width so that each group is one
            // stroke. Different groups do overlap, but `.lighten` means an
            // overlap takes the stronger of the two rather than both.
            var byWidth: [Double: CGMutablePath] = [:]
            var soft: [Double: CGMutablePath] = [:]
            for shape in shapes where !shape.isRing {
                let path = (shape.isSoft ? soft[shape.width] : byWidth[shape.width])
                    ?? CGMutablePath()
                path.addLines(between: shape.points.map { CGPoint(x: $0.x, y: $0.y) })
                if shape.isSoft { soft[shape.width] = path } else { byWidth[shape.width] = path }
            }
            for (widthInMetres, path) in byWidth {
                mask.setLineWidth(max(widthInMetres * metresToPoints + extra, thinnest))
                mask.addPath(path)
                mask.strokePath()
            }
            // The unsure ones: a much wider fade and never fully open, so
            // the map says the walk was somewhere about here without
            // picking a street and lighting it up.
            if !soft.isEmpty {
                let haze = min(CGFloat(alpha) * 0.68, 0.72)
                mask.setStrokeColor(UIColor(white: haze, alpha: 1).cgColor)
                for (widthInMetres, path) in soft {
                    mask.setLineWidth(max(widthInMetres * metresToPoints + extra * 2.4, thinnest))
                    mask.addPath(path)
                    mask.strokePath()
                }
            }
        }

        // Grey to fog: the darker the mask, the more fog there is.
        let pixels = pixelWidth * pixelHeight
        let rgba = UnsafeMutablePointer<UInt8>.allocate(capacity: pixels * 4)
        defer { rgba.deallocate() }
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, ignored: CGFloat = 0
        paint.veil.getRed(&red, green: &green, blue: &blue, alpha: &ignored)
        let r = Double(red), g = Double(green), b = Double(blue)
        var rimRed: CGFloat = 0, rimGreen: CGFloat = 0, rimBlue: CGFloat = 0
        paint.rim.getRed(&rimRed, green: &rimGreen, blue: &rimBlue, alpha: &ignored)
        let rr = Double(rimRed), rg = Double(rimGreen), rb = Double(rimBlue)
        let rimStrength = paint.rimStrength
        for index in 0..<pixels {
            // How open this pixel is: nought is full fog, one is clear.
            let open = Double(maskBytes[index]) / 255
            let fog = 1 - open
            // The rim lives where the fog is giving way, so it is brightest
            // halfway and nothing at either end. No second pass and no
            // second mask: the edge is already written in these bytes, and
            // this reads it straight off.
            let rim = rimStrength > 0 ? rimStrength * 4 * open * fog : 0
            // Premultiplied, which is what the bitmap below expects.
            let alpha = min(1, fog + rim)
            let pr = min(alpha, r * fog + rr * rim)
            let pg = min(alpha, g * fog + rg * rim)
            let pb = min(alpha, b * fog + rb * rim)
            rgba[index * 4] = UInt8(pr * 255)
            rgba[index * 4 + 1] = UInt8(pg * 255)
            rgba[index * 4 + 2] = UInt8(pb * 255)
            rgba[index * 4 + 3] = UInt8(alpha * 255)
        }
        guard let fogContext = CGContext(
                data: rgba, width: pixelWidth, height: pixelHeight,
                bitsPerComponent: 8, bytesPerRow: pixelWidth * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = fogContext.makeImage() else {
            context.fill(rect)
            return
        }
        context.saveGState()
        context.draw(image, in: rect)
        context.restoreGState()
    }
}

/// What the snapping worked out: the shapes the map opens, and the figures
/// that have to agree with them.
///
/// One value, because the picture and the numbers must never be from
/// different runs. Everything in it is derived from the saved fixes and can
/// be thrown away and worked out again.
struct SnappedWalking: Equatable, Sendable {
    var clearing: Clearing
    /// The ground opened, in square metres: streets at their opened width,
    /// filled blocks whole, and the soft areas off the network.
    var squareMetres: Double = 0
    /// How far has been walked along the network.
    var metresWalked: Double = 0
    var blocksFilled: Int = 0
    /// What share of each borough, neighbourhood and park this comes to.
    /// Worked out from the same squares as `squareMetres`, so the map and
    /// the percentages are one measurement rather than two.
    var progress: MapProgress? = nil

    static let nothing = SnappedWalking(clearing: Clearing(openings: []))

    var hasAnything: Bool { squareMetres > 0 }
}

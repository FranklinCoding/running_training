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
            // Dark mode needs less: the map is already dim, and the same
            // veil over it would put the city out altogether.
            case .light: return dark ? 0.30 : 0.38
            case .medium: return dark ? 0.44 : 0.56
            case .heavy: return dark ? 0.58 : 0.74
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
            veil: dark
                ? UIColor(red: 0.05, green: 0.09, blue: 0.13, alpha: 1)
                : UIColor(red: 0.42, green: 0.50, blue: 0.56, alpha: 1),
            strength: strength.value(dark: dark) * scale,
            feather: 9)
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
final class Clearing: Sendable {
    /// One opening, already in map points, with the width it opens.
    struct Shape {
        /// A polyline to stroke, or a ring to fill if `isRing`.
        var points: [MKMapPoint]
        /// Metres, end to end. Zero for a ring.
        var width: Double
        var isRing: Bool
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
            case .corridor(let points, let width), .ground(let points, let width):
                let mapPoints = points.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.latitude,
                                                                              longitude: $0.longitude)) }
                guard mapPoints.count >= 2 else { continue }
                shapes.append(Shape(points: mapPoints, width: width, isRing: false,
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

    init(clearing: Clearing, paint: FogPaint) {
        _clearing = clearing
        _paint = paint
    }

    /// Read on MapKit's threads, written on the main one.
    var clearing: Clearing {
        get { lock.withLock { _clearing } }
        set { lock.withLock { _clearing = newValue } }
    }

    var paint: FogPaint {
        get { lock.withLock { _paint } }
        set { lock.withLock { _paint = newValue } }
    }
}

final class FogRenderer: MKOverlayRenderer {
    private let log = Logger(subsystem: "com.reach.map", category: "fog")

    private var fog: FogOverlay? { overlay as? FogOverlay }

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

        // The fog.
        context.setFillColor(paint.veil.withAlphaComponent(CGFloat(paint.strength)).cgColor)
        context.fill(rect)

        let shapes = clearing.shapes(in: mapRect.insetBy(dx: -mapRect.width * 0.1,
                                                         dy: -mapRect.height * 0.1))
        guard !shapes.isEmpty else { return }

        // The openings, as one alpha mask.
        //
        // `zoomScale` is how many screen points one map point is, so a tile's
        // mask is its rect scaled by it. MapKit hands out tiles at a few fixed
        // zoom scales, and a mask bigger than the screen is never needed.
        let pixelWidth = Int((rect.width * CGFloat(zoomScale)).rounded(.up))
        let pixelHeight = Int((rect.height * CGFloat(zoomScale)).rounded(.up))
        guard pixelWidth > 0, pixelHeight > 0, pixelWidth <= 4_096, pixelHeight <= 4_096,
              let mask = CGContext(data: nil, width: pixelWidth, height: pixelHeight,
                                   bitsPerComponent: 8, bytesPerRow: pixelWidth,
                                   space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            return
        }

        mask.setFillColor(UIColor.black.cgColor)
        mask.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        // Map points to mask pixels.
        mask.scaleBy(x: CGFloat(zoomScale), y: CGFloat(zoomScale))
        mask.translateBy(x: -rect.minX, y: -rect.minY)
        // Keeps the strongest value rather than adding them, so overlapping
        // openings are a union and not a pile.
        mask.setBlendMode(.lighten)
        mask.setLineCap(.round)
        mask.setLineJoin(.round)

        let metresToPoints = MKMapPointsPerMeterAtLatitude(40.7)
        // The feather is in screen points, so it has to come back through the
        // zoom to be a width in map points.
        let featherInMapPoints = paint.feather / Double(zoomScale)

        // Weakest and widest first, then in towards a fully clear core. Each
        // ring is one stroke of one path, which is what keeps the gradient
        // smooth and seamless.
        let rings: [(inset: Double, alpha: CGFloat)] = [
            (1.00, 0.22), (0.72, 0.48), (0.44, 0.74), (0.16, 0.92), (0.0, 1.0)
        ]

        for (inset, alpha) in rings {
            mask.setStrokeColor(UIColor(white: 1, alpha: alpha).cgColor)
            mask.setFillColor(UIColor(white: 1, alpha: alpha).cgColor)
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
            for shape in shapes where !shape.isRing {
                let width = max(1, shape.width * metresToPoints - extra * 0 + extra)
                let path = byWidth[shape.width] ?? CGMutablePath()
                path.addLines(between: shape.points.map { CGPoint(x: $0.x, y: $0.y) })
                byWidth[shape.width] = path
                _ = width
            }
            for (widthInMetres, path) in byWidth {
                mask.setLineWidth(widthInMetres * metresToPoints + extra)
                mask.addPath(path)
                mask.strokePath()
            }
        }

        guard let image = mask.makeImage() else { return }
        // Taking the openings out of the fog: one pass, so the result is
        // exactly the mask and never a pile of partial clears.
        context.saveGState()
        context.setBlendMode(.destinationOut)
        context.draw(image, in: rect)
        context.restoreGState()
    }
}

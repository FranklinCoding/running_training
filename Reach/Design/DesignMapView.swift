#if DEBUG
import MapKit
import SwiftUI
import ReachCore

/// How a direction paints the map. The point of the brief's first rule is
/// that explored ground should be recognisable in a screenshot with no logo,
/// so each direction paints the same hexagons as a different material:
/// enamel paint, an LED board, ink on paper.
struct MapTreatment {
    enum Paint {
        /// Paint, not a sticker: the green is blended into the map so the
        /// street network, the block shapes and Apple's own street names
        /// read straight through it. A keyline runs round the outside.
        case enamel(EnamelPaint)
        /// One lit dot per hexagon, which merges into a shape when zoomed out.
        case board(dot: UIColor, glow: UIColor)
        /// Ink wash with hatching over it, like a printed map.
        case print(wash: UIColor, hatch: UIColor, edge: UIColor)
    }

    /// Apple's map is either light or dark; the wash does the rest.
    var dark: Bool
    /// Laid over the whole map to pull it towards the direction's paper.
    var wash: UIColor
    var washAlpha: CGFloat
    /// Below the labels, so street names stay Apple's own crisp white, or
    /// above them.
    var level: MKOverlayLevel = .aboveLabels
    /// Muted hides the city under the paint; the default keeps the street
    /// network drawn strongly enough to read through it.
    var emphasis: MKStandardMapConfiguration.EmphasisStyle = .muted
    var paint: Paint

    static func enamel(dark: Bool) -> MapTreatment {
        MapTreatment(dark: dark,
                     wash: dark ? UIColor(hex: 0x0B1512) : UIColor(hex: 0xEFEBDF),
                     // Light enough that the street network survives: the
                     // wash is there to take the colour out of Apple's parks
                     // and motorways, not to erase the city.
                     // Enough to knock Apple's parks and motorways back so
                     // the only strong colour left is where you walked.
                     washAlpha: dark ? 0.24 : 0.34,
                     level: .aboveRoads,
                     emphasis: .default,
                     paint: .enamel(dark ? .night : .day))
    }

    static func countdown(dark: Bool) -> MapTreatment {
        // The board is dark whatever the system is doing.
        MapTreatment(dark: true,
                     wash: UIColor(hex: 0x05060A),
                     washAlpha: dark ? 0.72 : 0.66,
                     paint: .board(dot: UIColor(hex: 0xFFB000).withAlphaComponent(0.95),
                                   glow: UIColor(hex: 0xFF9500).withAlphaComponent(0.55)))
    }

    static func atlas(dark: Bool) -> MapTreatment {
        MapTreatment(dark: dark,
                     wash: dark ? UIColor(hex: 0x141821) : UIColor(hex: 0xF0E7D4),
                     washAlpha: dark ? 0.62 : 0.62,
                     paint: .print(wash: dark ? UIColor(hex: 0xD1543F).withAlphaComponent(0.34)
                                              : UIColor(hex: 0xA83224).withAlphaComponent(0.30),
                                   hatch: dark ? UIColor(hex: 0xF0B3A2).withAlphaComponent(0.70)
                                               : UIColor(hex: 0x7A1F14).withAlphaComponent(0.65),
                                   edge: dark ? UIColor(hex: 0xE9E1CF).withAlphaComponent(0.30)
                                              : UIColor(hex: 0x1C1A16).withAlphaComponent(0.30)))
    }

    static func of(_ direction: DesignDirection, dark: Bool) -> MapTreatment {
        switch direction {
        case .enamel: return .enamel(dark: dark)
        case .countdown: return .countdown(dark: dark)
        case .atlas: return .atlas(dark: dark)
        }
    }
}

/// Enamel paint.
///
/// MapKit draws overlays into their own layer and composites that over the
/// map, so a Core Graphics blend mode in here blends against the other
/// overlays, not against the city: anything but straight alpha turns into an
/// opaque sheet and the streets disappear. So the paint is a translucent
/// coat, thin enough that the street network and the block shapes show
/// through it, and Apple's own street names are drawn on top of it because
/// the overlay sits below the label level.
struct EnamelPaint {
    /// The coat itself, already carrying its alpha.
    var coat: UIColor
    /// Round the outside of the whole painted shape.
    var keyline: UIColor
    /// The hexagon grid, close up.
    var grid: UIColor
    /// Wet paint: what a cell looks like the moment you reach it. This is
    /// the one place yellow is allowed, and it means the same thing here as
    /// everywhere else — something new.
    var fresh: UIColor

    static let day = EnamelPaint(coat: UIColor(hex: 0x0E5240).withAlphaComponent(0.84),
                                 // Dark on a light map: a white keyline is
                                 // invisible out here, whatever it does on
                                 // the sign itself.
                                 keyline: UIColor(hex: 0x0A3729).withAlphaComponent(0.92),
                                 grid: UIColor.white.withAlphaComponent(0.22),
                                 fresh: UIColor(hex: 0xF2B705).withAlphaComponent(0.95))

    static let night = EnamelPaint(coat: UIColor(hex: 0x1C8A67).withAlphaComponent(0.80),
                                   keyline: UIColor(hex: 0xF4F1E8).withAlphaComponent(0.92),
                                   grid: UIColor(hex: 0xF4F1E8).withAlphaComponent(0.20),
                                   fresh: UIColor(hex: 0xF2B705).withAlphaComponent(0.95))
}

/// Covers the whole map so Apple's colours sink towards the direction's own.
final class WashOverlay: NSObject, MKOverlay {
    let coordinate = CLLocationCoordinate2D(latitude: 40.7128, longitude: -73.9560)
    let boundingMapRect = MKMapRect.world
}

final class WashRenderer: MKOverlayRenderer {
    private let color: CGColor

    init(overlay: MKOverlay, color: UIColor, alpha: CGFloat) {
        self.color = color.withAlphaComponent(alpha).cgColor
        super.init(overlay: overlay)
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        context.setFillColor(color)
        context.fill(rect(for: mapRect))
    }
}

/// Draws the explored cells in a direction's material.
final class StyledHexRenderer: MKOverlayRenderer {
    private let paint: MapTreatment.Paint

    init(overlay: MKOverlay, paint: MapTreatment.Paint) {
        self.paint = paint
        super.init(overlay: overlay)
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let overlay = overlay as? HexOverlay else { return }
        let hexes = overlay.hexes(in: mapRect)
        guard !hexes.isEmpty else { return }
        let unit = 1 / Double(zoomScale)

        // Cells still painting themselves in are drawn separately, and ones
        // whose turn has not come yet are not drawn at all.
        let now = CACurrentMediaTime()
        var settled: [HexOverlay.Hex] = []
        var wet: [(HexOverlay.Hex, Double)] = []
        for hex in hexes {
            guard hex.paintedAt > 0 else { settled.append(hex); continue }
            let progress = (now - hex.paintedAt) / HexOverlay.paintDuration
            if progress >= 1 { settled.append(hex) } else if progress > 0 { wet.append((hex, progress)) }
        }

        switch paint {
        case let .enamel(paint):
            let path = outline(of: settled)

            // The keyline is stroked first and then painted over, which
            // leaves only its outer half showing: a line round the whole
            // painted shape without working out its union. Two screen points
            // wide at every zoom, so explored ground never reads as a park,
            // however far out you are.
            context.addPath(path)
            context.setStrokeColor(paint.keyline.cgColor)
            context.setLineWidth(2.0 * unit)
            context.setLineJoin(.round)
            context.strokePath()

            // Then everything inside the shape is cleared again, which
            // leaves only the outer half of that stroke: one line round the
            // whole painted area, without having to work out its union, and
            // without the stroke filling in the grout between the tiles.
            context.saveGState()
            context.setBlendMode(.clear)
            context.addPath(path)
            context.fillPath()
            context.restoreGState()

            // Tiles with grout between them, not one flat sheet. Each cell
            // is drawn a little smaller than it is, so a thin line of the
            // city shows between every pair: the street network reads
            // straight through the lattice, and a regular hexagonal weave is
            // nothing like the solid blob of a park.
            context.addPath(tiles(of: settled, unit: unit))
            context.setFillColor(paint.coat.cgColor)
            context.fillPath()

            // Ground reached while you are watching paints itself in, one
            // cell after the next in the order you walked them: a fleck of
            // yellow that grows to the size of the cell and then cools to
            // green.
            for (hex, progress) in wet {
                let grown = min(1, progress / 0.34)
                let eased = 1 - pow(1 - grown, 3)
                let cooled = max(0, (progress - 0.3) / 0.7)
                context.addPath(tiles(of: [hex], unit: unit, extraScale: 0.25 + 0.75 * eased))
                context.setFillColor(Self.mix(paint.fresh, paint.coat, cooled).cgColor)
                context.fillPath()
            }

        case let .board(dot, glow):
            context.setFillColor(dot.cgColor)
            context.setShadow(offset: .zero, blur: 3.5 * unit, color: glow.cgColor)
            for hex in hexes {
                let centre = point(for: MKMapPoint(x: hex.bounds.midX, y: hex.bounds.midY))
                // A dot a little smaller than its cell, so the grid breathes
                // at close range and fills in from a distance.
                let radius = rect(for: hex.bounds).width * 0.34
                context.fillEllipse(in: CGRect(x: centre.x - radius, y: centre.y - radius,
                                               width: radius * 2, height: radius * 2))
            }
            context.setShadow(offset: .zero, blur: 0, color: nil)

        case let .print(wash, hatch, edge):
            let path = outline(of: hexes)
            context.addPath(path)
            context.setFillColor(wash.cgColor)
            context.fillPath()

            // Hatching, clipped to the explored shape, at 45 degrees.
            context.saveGState()
            context.addPath(path)
            context.clip()
            let box = rect(for: mapRect).insetBy(dx: -8 * unit, dy: -8 * unit)
            let spacing = 5.0 * unit
            context.setStrokeColor(hatch.cgColor)
            context.setLineWidth(1.0 * unit)
            var x = box.minX - box.height
            while x < box.maxX {
                context.move(to: CGPoint(x: x, y: box.maxY))
                context.addLine(to: CGPoint(x: x + box.height, y: box.minY))
                x += spacing
            }
            context.strokePath()
            context.restoreGState()

            if unit < 2.2 {
                context.addPath(path)
                context.setStrokeColor(edge.cgColor)
                context.setLineWidth(0.5 * unit)
                context.strokePath()
            }
        }
    }

    /// Every cell shrunk towards its own centre by a hairline, so the gaps
    /// between them show the map. The gap is in screen points, so it looks
    /// the same at every zoom, and it is capped as a fraction of the cell so
    /// that from across the city the tiles close up into one shape.
    /// Blends two colours, for a cell cooling from fresh paint to enamel.
    static func mix(_ a: UIColor, _ b: UIColor, _ t: Double) -> UIColor {
        var ar: CGFloat = 0, ag: CGFloat = 0, ab: CGFloat = 0, aa: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        a.getRed(&ar, green: &ag, blue: &ab, alpha: &aa)
        b.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        let f = CGFloat(min(1, max(0, t)))
        return UIColor(red: ar + (br - ar) * f, green: ag + (bg - ag) * f,
                       blue: ab + (bb - ab) * f, alpha: aa + (ba - aa) * f)
    }

    private func tiles(of hexes: [HexOverlay.Hex], unit: Double, extraScale: Double = 1) -> CGPath {
        let path = CGMutablePath()
        for hex in hexes {
            let points = hex.points.map { point(for: $0) }
            let centre = point(for: MKMapPoint(x: hex.bounds.midX, y: hex.bounds.midY))
            let radius = rect(for: hex.bounds).width / 2
            guard radius > 0 else { continue }
            let gap = min(0.9 * unit, radius * 0.22)
            let scale = max(0.55, 1 - gap / radius) * extraScale
            path.addLines(between: points.map {
                CGPoint(x: centre.x + ($0.x - centre.x) * scale,
                        y: centre.y + ($0.y - centre.y) * scale)
            })
            path.closeSubpath()
        }
        return path
    }

    private func outline(of hexes: [HexOverlay.Hex]) -> CGPath {
        let path = CGMutablePath()
        for hex in hexes {
            path.addLines(between: hex.points.map { point(for: $0) })
            path.closeSubpath()
        }
        return path
    }
}

/// The map with the soft explored layer: either candidate A, a veil with
/// holes cut in it, or candidate B, a ribbon along the streets walked.
///
/// The city underneath is Apple's full-colour map, not the muted one: for A
/// the whole point is that colour comes back where you have been, and there
/// is nothing to come back to if the city has been drained first.
struct SoftMapView: UIViewRepresentable {
    let overlay: SoftOverlay
    let revision: Int
    let style: MapStyle
    let paint: SoftPaint
    var dark: Bool
    var region: MKCoordinateRegion = DesignMapView.brooklynAndManhattan
    var bottomInset: CGFloat = 0

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .default)
        configuration.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = configuration
        map.showsCompass = false
        map.showsScale = false
        map.showsUserLocation = false
        map.overrideUserInterfaceStyle = dark ? .dark : .light
        map.setRegion(region, animated: false)
        // Under the labels, both of them. Street names are the thing that
        // was hardest to read before, and leaving them on top means neither
        // the veil nor the ribbon can touch them.
        map.addOverlay(overlay, level: .aboveRoads)
        context.coordinator.shown = overlay
        context.coordinator.revision = revision
        map.layoutMargins.bottom = bottomInset
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        map.overrideUserInterfaceStyle = dark ? .dark : .light
        map.layoutMargins.bottom = bottomInset
        if context.coordinator.shown !== overlay || context.coordinator.style != style {
            if let previous = context.coordinator.shown { map.removeOverlay(previous) }
            context.coordinator.shown = overlay
            context.coordinator.style = style
            map.addOverlay(overlay, level: .aboveRoads)
        }
        if context.coordinator.revision != revision {
            context.coordinator.revision = revision
            context.coordinator.redraw()
        }
        if overlay.isAnimating { context.coordinator.keepDrawing(overlay) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(style: style, paint: paint) }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var style: MapStyle
        let paint: SoftPaint
        var revision = 0
        var shown: SoftOverlay?
        private weak var renderer: MKOverlayRenderer?
        private weak var drawing: SoftOverlay?
        private var link: CADisplayLink?

        init(style: MapStyle, paint: SoftPaint) {
            self.style = style
            self.paint = paint
        }

        deinit { link?.invalidate() }

        func redraw() { renderer?.setNeedsDisplay() }

        func keepDrawing(_ overlay: SoftOverlay) {
            drawing = overlay
            guard link == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(tick))
            // Rebuilding a blurred mask every frame is wasted work; the
            // paint flows on smoothly enough at a third of that.
            link.preferredFramesPerSecond = 20
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        @objc private func tick() {
            guard let drawing, drawing.isAnimating else {
                link?.invalidate()
                link = nil
                return
            }
            renderer?.setNeedsDisplay()
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let soft = overlay as? SoftOverlay else { return MKOverlayRenderer(overlay: overlay) }
            let made = SoftCoverageRenderer(overlay: soft, style: style, paint: paint)
            renderer = made
            if soft.isAnimating { keepDrawing(soft) }
            return made
        }
    }
}

/// The map, styled. Separate from `ExploredMapView` so the shipping map is
/// untouched while three directions are on the table.
struct DesignMapView: UIViewRepresentable {
    let overlay: HexOverlay
    let revision: Int
    let treatment: MapTreatment
    var region: MKCoordinateRegion = DesignMapView.brooklynAndManhattan
    /// Lets a screen shift the map up when a panel covers the bottom.
    var bottomInset: CGFloat = 0

    /// Frames the one-year test history close enough that a single hexagon
    /// is visible: the whole point of the first rule is that explored ground
    /// has a texture, and at city scale every direction is just a blob.
    static let brooklynAndManhattan = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 40.6830, longitude: -73.9720),
        span: MKCoordinateSpan(latitudeDelta: 0.040, longitudeDelta: 0.040))

    /// The three zooms the explored layer has to work at.
    enum Zoom: String, CaseIterable, Identifiable {
        case street
        case neighborhood
        case city

        var id: String { rawValue }

        var name: String {
            switch self {
            case .street: return "Street"
            case .neighborhood: return "Neighborhood"
            case .city: return "Whole city"
            }
        }

        var region: MKCoordinateRegion {
            switch self {
            case .street:
                // A few blocks of Park Slope: close enough to see which side
                // of the street the paint is on.
                return MKCoordinateRegion(
                    center: CLLocationCoordinate2D(latitude: 40.6730, longitude: -73.9800),
                    span: MKCoordinateSpan(latitudeDelta: 0.0045, longitudeDelta: 0.0045))
            case .neighborhood:
                return DesignMapView.brooklynAndManhattan
            case .city:
                // All five boroughs in one frame.
                return MKCoordinateRegion(
                    center: CLLocationCoordinate2D(latitude: 40.7120, longitude: -73.9350),
                    span: MKCoordinateSpan(latitudeDelta: 0.30, longitudeDelta: 0.30))
            }
        }
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat,
                                                      emphasisStyle: treatment.emphasis)
        configuration.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = configuration
        map.showsCompass = false
        map.showsScale = false
        map.showsUserLocation = false
        map.overrideUserInterfaceStyle = treatment.dark ? .dark : .light
        map.setRegion(region, animated: false)
        map.addOverlay(context.coordinator.wash, level: treatment.level)
        map.addOverlay(overlay, level: treatment.level)
        context.coordinator.shown = overlay
        context.coordinator.treatment = treatment
        context.coordinator.revision = revision
        map.layoutMargins.bottom = bottomInset
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        map.overrideUserInterfaceStyle = treatment.dark ? .dark : .light
        map.layoutMargins.bottom = bottomInset
        // A different overlay object means a different set of cells — the
        // replay hands over one with the last walk held back — so swap it
        // rather than redrawing the old one.
        if context.coordinator.shown !== overlay
            || context.coordinator.treatment?.washAlpha != treatment.washAlpha {
            context.coordinator.treatment = treatment
            if let previous = context.coordinator.shown { map.removeOverlay(previous) }
            context.coordinator.shown = overlay
            map.addOverlay(overlay, level: treatment.level)
        }
        if context.coordinator.revision != revision {
            context.coordinator.revision = revision
            // Redraw rather than re-add: taking the overlay off the map
            // would throw away the renderer, and with it any wet paint.
            context.coordinator.redraw()
        }
        if overlay.isPainting { context.coordinator.keepPainting(overlay) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(treatment: treatment) }

    final class Coordinator: NSObject, MKMapViewDelegate {
        let wash = WashOverlay()
        var treatment: MapTreatment?
        var revision = 0
        /// The overlay currently on the map, to notice a swap.
        var shown: HexOverlay?
        private weak var hexRenderer: MKOverlayRenderer?
        private weak var painting: HexOverlay?
        private var link: CADisplayLink?

        init(treatment: MapTreatment) {
            self.treatment = treatment
        }

        deinit { link?.invalidate() }

        func redraw() { hexRenderer?.setNeedsDisplay() }

        /// Runs only while there is wet paint on the map, then stops.
        func keepPainting(_ overlay: HexOverlay) {
            painting = overlay
            guard link == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        @objc private func tick() {
            guard let painting, painting.isPainting else {
                link?.invalidate()
                link = nil
                return
            }
            hexRenderer?.setNeedsDisplay()
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let treatment else { return MKOverlayRenderer(overlay: overlay) }
            if overlay is WashOverlay {
                return WashRenderer(overlay: overlay, color: treatment.wash, alpha: treatment.washAlpha)
            }
            if let hexes = overlay as? HexOverlay {
                let renderer = StyledHexRenderer(overlay: overlay, paint: treatment.paint)
                hexRenderer = renderer
                if hexes.isPainting { keepPainting(hexes) }
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}
#endif

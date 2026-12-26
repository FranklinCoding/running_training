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
        /// A solid painted plate with a keyline, like a street sign.
        case enamel(fill: UIColor, keyline: UIColor)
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
    var paint: Paint

    static func enamel(dark: Bool) -> MapTreatment {
        MapTreatment(dark: dark,
                     wash: dark ? UIColor(hex: 0x070C0A) : UIColor(hex: 0xF2EFE6),
                     washAlpha: dark ? 0.55 : 0.50,
                     paint: .enamel(fill: UIColor(hex: 0x0E4A38).withAlphaComponent(0.92),
                                    keyline: UIColor.white.withAlphaComponent(0.65)))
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

        switch paint {
        case let .enamel(fill, keyline):
            let path = outline(of: hexes)
            context.addPath(path)
            context.setFillColor(fill.cgColor)
            context.fillPath()
            // The keyline only exists close up; from the city it would turn
            // the whole shape into a grey mesh.
            if unit < 2.2 {
                context.addPath(path)
                context.setStrokeColor(keyline.cgColor)
                context.setLineWidth(0.6 * unit)
                context.strokePath()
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

    private func outline(of hexes: [HexOverlay.Hex]) -> CGPath {
        let path = CGMutablePath()
        for hex in hexes {
            path.addLines(between: hex.points.map { point(for: $0) })
            path.closeSubpath()
        }
        return path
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

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        configuration.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = configuration
        map.showsCompass = false
        map.showsScale = false
        map.showsUserLocation = false
        map.overrideUserInterfaceStyle = treatment.dark ? .dark : .light
        map.setRegion(region, animated: false)
        map.addOverlay(context.coordinator.wash, level: .aboveLabels)
        map.addOverlay(overlay, level: .aboveLabels)
        context.coordinator.treatment = treatment
        context.coordinator.revision = revision
        map.layoutMargins.bottom = bottomInset
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        map.overrideUserInterfaceStyle = treatment.dark ? .dark : .light
        map.layoutMargins.bottom = bottomInset
        if context.coordinator.treatment?.washAlpha != treatment.washAlpha
            || context.coordinator.revision != revision {
            context.coordinator.treatment = treatment
            context.coordinator.revision = revision
            map.removeOverlay(overlay)
            map.addOverlay(overlay, level: .aboveLabels)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(treatment: treatment) }

    final class Coordinator: NSObject, MKMapViewDelegate {
        let wash = WashOverlay()
        var treatment: MapTreatment?
        var revision = 0

        init(treatment: MapTreatment) {
            self.treatment = treatment
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let treatment else { return MKOverlayRenderer(overlay: overlay) }
            if overlay is WashOverlay {
                return WashRenderer(overlay: overlay, color: treatment.wash, alpha: treatment.washAlpha)
            }
            if overlay is HexOverlay {
                return StyledHexRenderer(overlay: overlay, paint: treatment.paint)
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}
#endif

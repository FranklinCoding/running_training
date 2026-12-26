import MapKit
import ReachCore
import SwiftUI

/// The map, with the painted streets drawn over it.
///
/// Explored ground used to be a hexagon mesh painted onto the map, and the
/// renderers for that lived here too. They are gone: the hexagons still do
/// every bit of the counting, they are simply not what is drawn any more.
/// `HexOverlay` stays because the recorder and the test-mode path drawer
/// still use it to hold the counted cells.

struct SoftMapView: UIViewRepresentable {
    let overlay: SoftOverlay
    let revision: Int
    let paint: SoftPaint
    var dark: Bool
    /// Where to open. The screens always pass one; the default is only
    /// so this is usable from a preview.
    var region = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 40.6830, longitude: -73.9720),
        span: MKCoordinateSpan(latitudeDelta: 0.040, longitudeDelta: 0.040))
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
        // Under the labels. Street names were the thing hardest to read
        // when explored ground was a solid plate, and putting the ribbon
        // beneath them means it can never cover one.
        map.addOverlay(overlay, level: .aboveRoads)
        context.coordinator.shown = overlay
        context.coordinator.revision = revision
        map.layoutMargins.bottom = bottomInset
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        map.overrideUserInterfaceStyle = dark ? .dark : .light
        map.layoutMargins.bottom = bottomInset
        if context.coordinator.shown !== overlay {
            if let previous = context.coordinator.shown { map.removeOverlay(previous) }
            context.coordinator.shown = overlay
            map.addOverlay(overlay, level: .aboveRoads)
        }
        if context.coordinator.revision != revision {
            context.coordinator.revision = revision
            context.coordinator.redraw()
        }
        if overlay.isAnimating { context.coordinator.keepDrawing(overlay) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(paint: paint) }

    final class Coordinator: NSObject, MKMapViewDelegate {
        let paint: SoftPaint
        var revision = 0
        var shown: SoftOverlay?
        private weak var renderer: MKOverlayRenderer?
        private weak var drawing: SoftOverlay?
        private var link: CADisplayLink?

        init(paint: SoftPaint) {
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
            let made = SoftCoverageRenderer(overlay: soft, paint: paint)
            renderer = made
            if soft.isAnimating { keepDrawing(soft) }
            return made
        }
    }
}

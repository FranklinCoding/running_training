#if DEBUG
import MapKit
import ReachCore
import SwiftUI

/// A map you can draw a route on with a finger.
///
/// While `isDrawing` is on, the map's own pan and zoom are switched off and a
/// pan gesture collects points instead. Switch it off to move the map around
/// before drawing the next stretch.
struct PathDrawingMapView: UIViewRepresentable {
    @Binding var path: [GeoCoordinate]
    var isDrawing: Bool
    /// Hexagons already in the test store, so you can see what you are adding to.
    var overlay: HexOverlay
    var revision: Int

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        configuration.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = configuration
        map.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 40.6900, longitude: -73.9800),
                                         span: MKCoordinateSpan(latitudeDelta: 0.06, longitudeDelta: 0.06)),
                      animated: false)
        map.addOverlay(overlay, level: .aboveRoads)

        let pan = UIPanGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        map.addGestureRecognizer(pan)
        context.coordinator.map = map
        context.coordinator.pan = pan
        context.coordinator.revision = revision
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.pan?.isEnabled = isDrawing
        map.isScrollEnabled = !isDrawing
        map.isZoomEnabled = !isDrawing

        if context.coordinator.revision != revision {
            context.coordinator.revision = revision
            context.coordinator.hexRenderer?.setNeedsDisplay()
        }
        context.coordinator.redrawRoute(path)
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: PathDrawingMapView
        weak var map: MKMapView?
        weak var pan: UIPanGestureRecognizer?
        var hexRenderer: HexOverlayRenderer?
        var revision = 0
        private var route: MKPolyline?
        private var drawnCount = 0

        init(parent: PathDrawingMapView) {
            self.parent = parent
        }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let map, parent.isDrawing else { return }
            let point = gesture.location(in: map)
            let coordinate = map.convert(point, toCoordinateFrom: map)
            let next = GeoCoordinate(latitude: coordinate.latitude, longitude: coordinate.longitude)

            switch gesture.state {
            case .began:
                parent.path.append(next)
            case .changed:
                // Thin the stream: one point every few metres is plenty, and
                // keeps the polyline cheap to redraw.
                if let last = parent.path.last, Geo.distance(last, next) < 12 { return }
                parent.path.append(next)
            default:
                break
            }
        }

        func redrawRoute(_ path: [GeoCoordinate]) {
            guard let map, path.count != drawnCount else { return }
            drawnCount = path.count
            if let route { map.removeOverlay(route) }
            guard path.count > 1 else {
                route = nil
                return
            }
            let line = MKPolyline(coordinates: path.map { CLLocationCoordinate2D($0) }, count: path.count)
            route = line
            map.addOverlay(line, level: .aboveLabels)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let hexes = overlay as? HexOverlay {
                let renderer = HexOverlayRenderer(overlay: hexes)
                hexRenderer = renderer
                return renderer
            }
            if let line = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: line)
                renderer.strokeColor = UIColor.systemBlue
                renderer.lineWidth = 4
                renderer.lineCap = .round
                renderer.lineJoin = .round
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}
#endif

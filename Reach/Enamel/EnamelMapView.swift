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
    /// Whether to show the blue dot at all. Off until location has been
    /// allowed, so the map does not ask for a permission the onboarding
    /// has not explained yet.
    var showsUser = false
    /// Follow mode, owned by the screen so the sign-shaped button outside
    /// the map can show what it is and change it.
    @Binding var following: MKUserTrackingMode

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .default)
        configuration.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = configuration
        map.showsCompass = false
        map.showsScale = false
        map.showsUserLocation = showsUser
        // The dot follows the map's tint, which would otherwise be the
        // app's amber — and amber means new ground and nothing else.
        // Apple's blue is also the one colour every iPhone owner already
        // reads as "you are here", and it is nothing like the ribbon.
        map.tintColor = .systemBlue
        map.overrideUserInterfaceStyle = dark ? .dark : .light
        map.setRegion(region, animated: false)
        // Under the labels. Street names were the thing hardest to read
        // when explored ground was a solid plate, and putting the ribbon
        // beneath them means it can never cover one.
        map.addOverlay(overlay, level: .aboveRoads)
        context.coordinator.shown = overlay
        context.coordinator.revision = revision
        map.layoutMargins.bottom = bottomInset
        map.setUserTrackingMode(following, animated: false)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        map.overrideUserInterfaceStyle = dark ? .dark : .light
        map.layoutMargins.bottom = bottomInset
        map.showsUserLocation = showsUser

        // Switching the phone to dark mode while the map is open used to
        // leave the line in its day colours: the renderer is built once,
        // with the paint it was given, and MapKit keeps it for as long as
        // the overlay is on the map. Taking the overlay off and putting it
        // back is what makes MapKit ask for a renderer again.
        if context.coordinator.paint != paint {
            context.coordinator.paint = paint
            if let shown = context.coordinator.shown {
                map.removeOverlay(shown)
                map.addOverlay(shown, level: .aboveRoads)
            }
        }
        // Only when it actually differs: setting the same mode again
        // re-centres the map under someone who is reading it.
        if map.userTrackingMode != following {
            map.setUserTrackingMode(following, animated: true)
        }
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

    func makeCoordinator() -> Coordinator {
        Coordinator(paint: paint) { mode in following = mode }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        /// Not a `let`: the map is repainted when the phone changes
        /// appearance while it is open.
        var paint: SoftPaint
        /// Tells the screen when MapKit drops follow mode of its own
        /// accord, which it does the moment the map is panned.
        let followingChanged: (MKUserTrackingMode) -> Void
        var revision = 0
        var shown: SoftOverlay?
        private weak var renderer: MKOverlayRenderer?
        private weak var drawing: SoftOverlay?
        private var link: CADisplayLink?

        init(paint: SoftPaint, followingChanged: @escaping (MKUserTrackingMode) -> Void) {
            self.paint = paint
            self.followingChanged = followingChanged
        }

        func mapView(_ mapView: MKMapView, didChange mode: MKUserTrackingMode, animated: Bool) {
            followingChanged(mode)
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

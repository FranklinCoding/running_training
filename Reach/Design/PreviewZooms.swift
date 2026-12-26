// The fixed viewpoints the design preview opens at.
//
// The map itself ships; these do not. The real app opens on the ground you
// have actually walked, which is never the same twice and is no use for
// comparing two drawings of it.
#if DEBUG
import MapKit

enum DesignMapView {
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
                    span: MKCoordinateSpan(latitudeDelta: 0.21, longitudeDelta: 0.21))
            }
        }
    }

}
#endif

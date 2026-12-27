import CoreLocation
import Observation
import ReachCore

/// Which borough the phone is in, worked out on the phone.
///
/// The borough page opens where you are standing. If you are outside New
/// York, or location is off or not yet known, it opens on all five and lets
/// you pick — it never guesses, and it never falls back to Manhattan just
/// because Manhattan is first in the list.
@Observable
@MainActor
final class CurrentBorough: NSObject, CLLocationManagerDelegate {
    enum Where: Equatable {
        /// Nothing asked yet, or nothing known yet.
        case unknown
        case locating
        /// Standing in one of the five.
        case inside(String)
        /// Somewhere else, or location unavailable. Show all five.
        case elsewhere
    }

    private(set) var place: Where = .unknown
    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    /// Asks once. Safe to call every time the page appears.
    func resolve() {
        guard place == .unknown else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            place = .locating
            // A fix already in hand beats waiting for a new one.
            if let known = manager.location {
                settle(known)
            } else {
                manager.requestLocation()
            }
        case .notDetermined:
            // Reach asks for location when recording starts, not here. Until
            // then there is nothing to go on.
            place = .elsewhere
        default:
            place = .elsewhere
        }
    }

    /// For test mode and the preview harness: pretend to be somewhere.
    func pretend(_ coordinate: GeoCoordinate?) {
        guard let coordinate else {
            place = .elsewhere
            return
        }
        place = Self.borough(at: coordinate).map { .inside($0) } ?? .elsewhere
    }

    /// Which borough a point is in, by the same boundaries everything else
    /// uses: the hexagon under your feet, looked up in the bundled city.
    private static func borough(at coordinate: GeoCoordinate) -> String? {
        guard let geography = CityGeography.shared,
              let cell = H3.cell(at: coordinate) else { return nil }
        return geography.borough(of: cell)?.id
    }

    private func settle(_ location: CLLocation) {
        let coordinate = GeoCoordinate(latitude: location.coordinate.latitude,
                                       longitude: location.coordinate.longitude)
        place = Self.borough(at: coordinate).map { .inside($0) } ?? .elsewhere
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in settle(last) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in if place == .locating { place = .elsewhere } }
    }
}

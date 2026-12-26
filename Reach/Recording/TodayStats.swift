import CoreLocation
import MapKit
import ReachCore
import SwiftData
import SwiftUI

/// The two pieces the Recording tab left behind when it was folded into
/// Settings: today's figures, and the raw-fix map that checks what
/// recording actually captured.
struct TodayStats {
    var samples: [LocationSample] = []
    var fixes: Int { samples.count }
    var metres: Double = 0

    init() {}

    init(samples: [LocationSample]) {
        self.samples = samples
        // Only count legs between closely spaced fixes, so GPS gaps don't add phantom distance.
        var total = 0.0
        for (a, b) in zip(samples, samples.dropFirst()) where b.timestamp - a.timestamp <= 120 {
            total += Geo.distance(a.coordinate, b.coordinate)
        }
        metres = total
    }
}

/// Raw fixes on a SwiftUI map, for checking what recording captured.
struct TrackMapView: View {
    let samples: [LocationSample]

    var body: some View {
        Map {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                MapPolyline(coordinates: segment)
                    .stroke(.blue, lineWidth: 3)
            }
            if let first = samples.first {
                Marker("Start", systemImage: "flag", coordinate: CLLocationCoordinate2D(first.coordinate))
                    .tint(.green)
            }
            if let last = samples.last {
                Marker("Latest", systemImage: "location", coordinate: CLLocationCoordinate2D(last.coordinate))
                    .tint(.red)
            }
        }
    }

    /// Split at GPS gaps and thin to keep the map responsive.
    private var segments: [[CLLocationCoordinate2D]] {
        let step = max(1, samples.count / 3000)
        var result: [[CLLocationCoordinate2D]] = []
        var current: [CLLocationCoordinate2D] = []
        var previous: LocationSample?
        for (i, s) in samples.enumerated() where i % step == 0 || i == samples.count - 1 {
            if let previous, s.timestamp - previous.timestamp > 120, !current.isEmpty {
                result.append(current)
                current = []
            }
            current.append(CLLocationCoordinate2D(s.coordinate))
            previous = s
        }
        if current.count > 1 { result.append(current) }
        return result
    }
}

extension Permissions {
    var locationDescription: String {
        switch location {
        case .authorizedAlways: return isPrecise ? "Always" : "Always, approximate"
        case .authorizedWhenInUse: return "While using the app"
        case .denied: return "Off"
        case .restricted: return "Restricted"
        case .notDetermined: return "Not asked"
        @unknown default: return "Unknown"
        }
    }

    var motionDescription: String {
        guard MotionMonitor.isAvailable else { return "Not available" }
        switch motion {
        case .authorized: return "On"
        case .denied: return "Off"
        case .restricted: return "Restricted"
        case .notDetermined: return "Not asked"
        @unknown default: return "Unknown"
        }
    }
}

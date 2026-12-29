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
    /// What the phone said was happening, so riding can be told from
    /// walking. Empty is fine: then everything is drawn as recorded,
    /// which is what it is.
    var spells: [GapWitness.Spell] = []

    var body: some View {
        Map {
            ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                MapPolyline(coordinates: piece.points)
                    .stroke(piece.colour, lineWidth: piece.travel == .onFoot ? 3 : 2)
            }
            // Fixes that joined no line at all: a lone reading after a
            // break, which is what shows on the map as a circle a block
            // past the end of a walk.
            ForEach(Array(strays.enumerated()), id: \.offset) { _, stray in
                Marker("", systemImage: "circle.dotted", coordinate: stray)
                    .tint(.orange)
            }
            if let first = samples.first {
                Marker("Start", systemImage: "flag",
                       coordinate: CLLocationCoordinate2D(first.coordinate))
                    .tint(.green)
            }
            if let last = samples.last {
                Marker("Latest", systemImage: "location",
                       coordinate: CLLocationCoordinate2D(last.coordinate))
                    .tint(.red)
            }
        }
    }

    struct Piece {
        var travel: TravelJudge.Travel
        var points: [CLLocationCoordinate2D]
        /// Blue on foot, grey riding, faded for a rest, so the shape of a
        /// day can be read off the picture.
        var colour: Color {
            switch travel {
            case .onFoot: return .blue
            case .riding: return .gray
            case .unclear: return .blue.opacity(0.35)
            }
        }
    }

    /// The track, split by what was happening and by the gaps.
    private var pieces: [Piece] {
        let judge = TravelJudge()
        let stretches = judge.judge(samples, spells: spells)
        let step = max(1, samples.count / 3_000)
        let thinned = samples.enumerated()
            .filter { $0.offset % step == 0 || $0.offset == samples.count - 1 }
            .map(\.element)

        var result: [Piece] = []
        var current: [CLLocationCoordinate2D] = []
        var currentTravel: TravelJudge.Travel = .unclear
        var previous: LocationSample?

        for sample in thinned {
            let travel = stretches.first {
                $0.start <= sample.timestamp && $0.end >= sample.timestamp
            }?.travel ?? .unclear
            let broke = previous.map { sample.timestamp - $0.timestamp > 120 } ?? false
            if travel != currentTravel || broke {
                if current.count > 1 {
                    result.append(Piece(travel: currentTravel, points: current))
                }
                // The last point of one piece starts the next, so a change
                // of colour does not leave a hole in the line.
                current = broke ? [] : Array(current.suffix(1))
                currentTravel = travel
            }
            current.append(CLLocationCoordinate2D(sample.coordinate))
            previous = sample
        }
        if current.count > 1 { result.append(Piece(travel: currentTravel, points: current)) }
        return result
    }

    /// Fixes with no neighbour inside two minutes: they draw no line, and
    /// on the map they are the stray circles.
    private var strays: [CLLocationCoordinate2D] {
        var found: [CLLocationCoordinate2D] = []
        for (index, sample) in samples.enumerated() {
            let before = index > 0 ? sample.timestamp - samples[index - 1].timestamp : .infinity
            let after = index + 1 < samples.count
                ? samples[index + 1].timestamp - sample.timestamp : .infinity
            if before > 120, after > 120 {
                found.append(CLLocationCoordinate2D(sample.coordinate))
            }
        }
        return found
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

/// The raw track for any day, not only today.
///
/// Looking at one day at a time was enough while the question was "did it
/// record anything just now". The questions now are about yesterday
/// evening: where the line broke, which part was a bus, where the stray
/// circle came from. So the day can be stepped back through, and what is
/// drawn says which parts were walked, ridden, or unaccounted for.
struct RawTrackScreen: View {
    @Binding var daysBack: Int
    @Environment(\.modelContext) private var context
    @State private var samples: [LocationSample] = []
    @State private var spells: [GapWitness.Spell] = []
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            TrackMapView(samples: samples, spells: spells)
            legend
        }
        .task(id: daysBack) { await load() }
    }

    private var legend: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                Button {
                    daysBack += 1
                } label: {
                    Label("Earlier", systemImage: "chevron.left")
                }
                Spacer()
                Text(loading ? "Reading…" : "\(samples.count) fixes")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    daysBack = max(0, daysBack - 1)
                } label: {
                    Label("Later", systemImage: "chevron.right")
                }
                .disabled(daysBack == 0)
            }
            .font(.subheadline)

            HStack(spacing: 16) {
                key(.blue, "walked")
                key(.gray, "ridden")
                key(.blue.opacity(0.35), "resting or unclear")
                key(.orange, "on its own")
            }
            .font(.caption)
        }
        .padding(.horizontal)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func key(_ colour: Color, _ name: String) -> some View {
        HStack(spacing: 5) {
            Capsule().fill(colour).frame(width: 16, height: 4)
            Text(name).foregroundStyle(.secondary)
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: Date()).addingTimeInterval(
            -Double(daysBack) * 24 * 3600)
        let next = day.addingTimeInterval(24 * 3600)
        let store = RecordingStore(context: context)
        samples = store.samples(since: day).filter {
            $0.timestamp < next.timeIntervalSince1970
        }
        spells = AppServices.shared.activity.spells(from: day, to: next)
    }
}

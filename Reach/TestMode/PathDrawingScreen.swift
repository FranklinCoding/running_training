#if DEBUG
import ReachCore
import SwiftUI

/// Draw a route, say when it happened and how fast, then play it into the
/// test store through the real filter, tracer and database.
struct PathDrawingScreen: View {
    @Environment(TestModeController.self) private var testMode
    @Environment(\.dismiss) private var dismiss

    @State private var path: [GeoCoordinate] = []
    @State private var isDrawing = true
    @State private var mode: TravelMode = .walk
    @State private var start = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: .now) ?? .now
    @State private var speed: PlaybackSpeed = .fast

    private var lengthMetres: Double { Geo.pathLength(path) }

    private var durationText: String {
        let seconds = SyntheticWalk.duration(of: path, mode: mode)
        guard seconds > 0 else { return "—" }
        let minutes = Int((seconds / 60).rounded())
        return minutes < 1 ? "under a minute" : "\(minutes) min"
    }

    var body: some View {
        VStack(spacing: 0) {
            PathDrawingMapView(path: $path, isDrawing: isDrawing,
                               overlay: testMode.coverage.overlay,
                               revision: testMode.coverage.revision)
                .overlay(alignment: .top) {
                    Text(isDrawing ? "Drag to draw a route" : "Move the map, then switch drawing back on")
                        .font(.footnote)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 8)
                }

            controls
        }
        .navigationTitle("Draw a path")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Toggle("Draw", systemImage: "scribble", isOn: $isDrawing)
                    .toggleStyle(.button)
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 14) {
            HStack {
                Label {
                    Text(lengthMetres < 1000
                         ? "\(Int(lengthMetres)) m"
                         : String(format: "%.2f km", lengthMetres / 1000))
                        .monospacedDigit()
                } icon: {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                }
                Spacer()
                Text(durationText)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button("Undo", systemImage: "arrow.uturn.backward") { path.removeLast(min(10, path.count)) }
                    .labelStyle(.iconOnly)
                    .disabled(path.isEmpty)
                Button("Clear", systemImage: "trash") { path.removeAll() }
                    .labelStyle(.iconOnly)
                    .disabled(path.isEmpty)
            }
            .font(.subheadline)

            Picker("Speed", selection: $mode) {
                ForEach(TravelMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)

            DatePicker("Started", selection: $start, in: ...Date())
                .font(.subheadline)

            Picker("Play back", selection: $speed) {
                ForEach(PlaybackSpeed.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            Button {
                testMode.play(path: path, mode: mode, start: start, speed: speed)
                dismiss()
            } label: {
                Text("Play it").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(path.count < 2 || testMode.isBusy)

            if !testMode.isOn {
                Text("Test mode is off, so you won't see this on the map until you switch it on.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(16)
        .background(.bar)
    }
}
#endif

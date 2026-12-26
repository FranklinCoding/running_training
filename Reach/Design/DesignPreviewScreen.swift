#if DEBUG
import ReachCore
import SwiftUI

/// Stage 2's gallery: open the Map and a borough page in each of the three
/// directions, drawn from whatever is in the test database.
///
/// This is scaffolding for choosing a direction, not a feature. When one is
/// picked it becomes the app's real Map screen and this screen goes.
struct DesignPreviewScreen: View {
    @Environment(TestModeController.self) private var testMode
    @Environment(LocationRecorder.self) private var recorder
    @State private var data = DesignPreviewData()
    @State private var boroughID: String?
    @State private var shown: Shown?

    struct Shown: Identifiable {
        let direction: DesignDirection
        let section: PreviewSection
        let boroughID: String
        var id: String { direction.rawValue + section.rawValue + boroughID }
    }

    private var selectedBorough: String {
        boroughID ?? data.busiestBorough?.id ?? PreviewGeography.brooklyn.id
    }

    var body: some View {
        Form {
            Section {
                if data.totalCells == 0 {
                    Text("The test database is empty. Build a preset first — the one-year preset is what these screens were designed against.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(Figures.count(data.totalCells)) hexagons · \(Figures.squareKilometres(data.squareKilometres)) km² of generated data.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Picker("Borough", selection: Binding(get: { selectedBorough },
                                                     set: { boroughID = $0 })) {
                    ForEach(data.boroughs) { borough in
                        Text("\(borough.name) · \(Figures.percent(borough.fraction))%").tag(borough.id)
                    }
                }
            } header: {
                Text("Test data")
            }

            ForEach(DesignDirection.allCases) { direction in
                Section {
                    Button("Map") {
                        shown = Shown(direction: direction, section: .map, boroughID: selectedBorough)
                    }
                    .accessibilityIdentifier("\(direction.rawValue)-map")
                    Button("Borough page") {
                        shown = Shown(direction: direction, section: .boroughs, boroughID: selectedBorough)
                    }
                    .accessibilityIdentifier("\(direction.rawValue)-borough")
                } header: {
                    Text(direction.name)
                } footer: {
                    Text(direction.idea)
                }
            }
        }
        .navigationTitle("Design directions")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { data.reload(from: testMode.store.context) }
        .fullScreenCover(item: $shown) { shown in
            DesignScreenHost(shown: shown, data: data, coverage: testMode.coverage,
                             isRecording: recorder.isRunning) {
                self.shown = nil
            }
        }
    }
}

/// Shows one direction's screen full bleed, with nothing of this harness on
/// top of it: the only way out is a transparent target in the top corner, so
/// a screenshot shows the design and nothing else.
struct DesignScreenHost: View {
    let shown: DesignPreviewScreen.Shown
    let data: DesignPreviewData
    let coverage: CoverageModel
    let isRecording: Bool
    let close: () -> Void

    private var progress: PreviewGeography.BoroughProgress? {
        data.borough(shown.boroughID)
    }

    var body: some View {
        content
            .overlay(alignment: .topTrailing) {
                Button(action: close) {
                    Color.white.opacity(0.001)
                        .frame(width: 60, height: 60)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("closeDesignPreview")
                .accessibilityLabel("Close the preview")
            }
    }

    @ViewBuilder
    private var content: some View {
        switch (shown.direction, shown.section) {
        case (.enamel, .map):
            EnamelMapScreen(data: data, coverage: coverage, isRecording: isRecording)
        case (.countdown, .map):
            CountdownMapScreen(data: data, coverage: coverage, isRecording: isRecording)
        case (.atlas, .map):
            AtlasMapScreen(data: data, coverage: coverage, isRecording: isRecording)
        case (.enamel, _):
            if let progress { EnamelBoroughScreen(progress: progress) } else { missing }
        case (.countdown, _):
            if let progress { CountdownBoroughScreen(progress: progress) } else { missing }
        case (.atlas, _):
            if let progress {
                AtlasBoroughScreen(progress: progress,
                                   centres: data.centresByBorough[progress.id] ?? [],
                                   sheetNumber: (PreviewGeography.boroughs.firstIndex { $0.id == progress.id } ?? 0) + 1,
                                   sheetCount: PreviewGeography.boroughs.count)
            } else { missing }
        }
    }

    /// Never a blank screen: say what is missing.
    private var missing: some View {
        VStack(spacing: 8) {
            Text("No borough to show")
            Text("asked for \(shown.boroughID) · \(data.boroughs.count) boroughs · \(data.totalCells) cells")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}

/// Opening one direction's screen straight from a launch argument, so the
/// screenshot harness never has to find its way back out of a cover.
///
///     -designPreview enamel-map
///     -designPreview countdown-borough
///
/// Debug builds only, like everything else here.
struct DesignPreviewRequest {
    let direction: DesignDirection
    let section: PreviewSection

    static func fromDefaults() -> DesignPreviewRequest? {
        guard let raw = UserDefaults.standard.string(forKey: "designPreview") else { return nil }
        let parts = raw.split(separator: "-")
        guard parts.count == 2, let direction = DesignDirection(rawValue: String(parts[0])) else { return nil }
        return DesignPreviewRequest(direction: direction,
                                    section: parts[1] == "map" ? .map : .boroughs)
    }
}

struct DesignPreviewStandalone: View {
    let request: DesignPreviewRequest
    @Environment(TestModeController.self) private var testMode
    @Environment(LocationRecorder.self) private var recorder
    @State private var data = DesignPreviewData()

    var body: some View {
        DesignScreenHost(shown: .init(direction: request.direction,
                                      section: request.section,
                                      boroughID: data.busiestBorough?.id ?? PreviewGeography.brooklyn.id),
                         data: data,
                         coverage: testMode.coverage,
                         isRecording: recorder.isRunning,
                         close: {})
            .onAppear { data.reload(from: testMode.store.context) }
    }
}

#endif

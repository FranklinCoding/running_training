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
        /// Nil opens the chooser: which borough you are in is worked out on
        /// the phone, and when it cannot be, all five are offered.
        var boroughID: String?
        /// Opens the map with the last stretch of new ground held back, then
        /// paints it in along the path a second later.
        var replay: Bool = false
        var style: MapStyle = .veil
        var zoom: DesignMapView.Zoom = .neighborhood
        var oneWalkOnly: Bool = false
        var id: String {
            direction.rawValue + section.rawValue + (boroughID ?? "-")
                + style.rawValue + zoom.rawValue + (replay ? "+" : "")
        }
    }

    @State private var style: MapStyle = .veil
    @State private var zoom: DesignMapView.Zoom = .neighborhood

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
                    Text("\(Figures.count(data.totalCells)) hexagons · \(Figures.area(squareMetres: data.squareMetres).value) \(Figures.area(squareMetres: data.squareMetres).symbol.lowercased()) of generated data.")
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

            Section {
                Picker("Explored layer", selection: $style) {
                    ForEach(MapStyle.allCases) { Text($0.name).tag($0) }
                }
                Picker("Zoom", selection: $zoom) {
                    ForEach(DesignMapView.Zoom.allCases) { Text($0.name).tag($0) }
                }
            } header: {
                Text("Map")
            } footer: {
                Text("Hexagons still do the counting. These are two ways of showing the ground they stand for.")
            }

            ForEach(DesignDirection.allCases) { direction in
                Section {
                    Button("Map") {
                        shown = Shown(direction: direction, section: .map,
                                      boroughID: selectedBorough, style: style, zoom: zoom)
                    }
                    .accessibilityIdentifier("\(direction.rawValue)-map")
                    if direction == .enamel {
                        Button("Map, painting the last walk in") {
                            shown = Shown(direction: direction, section: .map,
                                          boroughID: selectedBorough, replay: true,
                                          style: style, zoom: zoom)
                        }
                        .accessibilityIdentifier("\(direction.rawValue)-replay")
                    }
                    Button("Borough page") {
                        shown = Shown(direction: direction, section: .boroughs,
                                      boroughID: selectedBorough, style: style, zoom: zoom)
                    }
                    .accessibilityIdentifier("\(direction.rawValue)-borough")
                    if direction == .enamel {
                        Button("Borough page, as it opens on the phone") {
                            shown = Shown(direction: direction, section: .boroughs,
                                          boroughID: nil, style: style, zoom: zoom)
                        }
                        .accessibilityIdentifier("enamel-borough-located")
                    }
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
    /// Holds everything but the last walk, until the last walk is added.
    @State private var replay: CoverageModel?
    /// The soft layer's own overlay: cells for the veil, lines for the
    /// ribbon. One object for the life of the screen, swapped only when the
    /// replay hands over a different set of ground.
    @State private var soft: SoftOverlay?
    @State private var located = CurrentBorough()
    /// Set when the chooser has been used, or the plate tapped to go back.
    @State private var chosen: String??

    /// Which borough the page is on: the one asked for, the one the phone
    /// says it is in, or none at all, which opens the chooser.
    private var boroughID: String? {
        if let chosen { return chosen }
        if let asked = shown.boroughID { return asked }
        if case let .inside(id) = located.place { return id }
        return nil
    }

    private var progress: PreviewGeography.BoroughProgress? {
        boroughID.flatMap { data.borough($0) }
    }

    /// What the map draws: the real test coverage, or the replay.
    private var shownCoverage: CoverageModel { replay ?? coverage }

    var body: some View {
        content
            .onAppear { located.resolve() }
            .task(id: shown.id) {
                // The store is read on appear, which can land after this
                // does; wait for it rather than drawing an empty map.
                var waited = 0
                while !data.isLoaded, waited < 80, !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    waited += 1
                }
                guard shown.replay else {
                    if shown.oneWalkOnly {
                        // One walk on its own, so it can be looked for at
                        // city scale.
                        soft = SoftOverlay(hexes: HexOverlay.of(data.replayCells),
                                           lines: data.replayRoutes)
                    } else {
                        soft = SoftOverlay(hexes: coverage.overlay, lines: data.routes)
                    }
                    return
                }
                guard !data.replayCells.isEmpty else { return }

                // Loops, so the animation can be watched more than once
                // without relaunching. This is the preview harness; the real
                // map paints new ground in once, as you walk it.
                while !Task.isCancelled {
                    let held = CoverageModel(cells: data.restCells)
                    let overlay = SoftOverlay(hexes: held.overlay, lines: data.restRoutes)
                    replay = held
                    soft = overlay
                    try? await Task.sleep(nanoseconds: 900_000_000)
                    held.add(data.replayCells)
                    overlay.add(data.replayRoutes, over: 2.6)
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                }
            }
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
            // The map waits for its overlay rather than being given an
            // empty one: MapKit stops asking a renderer that draws nothing.
            if let soft {
                EnamelMapScreen(data: data, coverage: shownCoverage, isRecording: isRecording,
                                style: shown.style, overlay: soft, zoom: shown.zoom)
            } else {
                Color(light: 0xF2EFE6, dark: 0x0B100E).ignoresSafeArea()
            }
        case (.countdown, .map):
            CountdownMapScreen(data: data, coverage: coverage, isRecording: isRecording)
        case (.atlas, .map):
            AtlasMapScreen(data: data, coverage: coverage, isRecording: isRecording)
        case (.enamel, _):
            if let progress {
                EnamelBoroughScreen(progress: progress,
                                    cells: data.cellsByBorough[progress.id] ?? [],
                                    lines: data.routesByBorough[progress.id] ?? [],
                                    style: shown.style,
                                    chooseAgain: { chosen = .some(nil) })
            } else if data.boroughs.isEmpty {
                missing
            } else {
                EnamelBoroughChooser(boroughs: data.boroughs,
                                     reason: located.place == .elsewhere
                                        ? .outsideTheCity : .locationUnavailable) { id in
                    chosen = .some(id)
                }
            }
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
///     -designPreview enamel-map-replay -mapStyle ribbon -mapZoom city
///
/// `-boroughFrom located` leaves the borough to the phone, which is how it
/// behaves in the hand.
///
/// Debug builds only, like everything else here.
struct DesignPreviewRequest {
    let direction: DesignDirection
    let section: PreviewSection
    var replay = false
    var style: MapStyle = .veil
    var zoom: DesignMapView.Zoom = .neighborhood
    var locateBorough = false
    /// Shows only the most recent stretch of walking, to see whether one
    /// short walk can be found at city scale.
    var oneWalkOnly = false

    static func fromDefaults() -> DesignPreviewRequest? {
        let defaults = UserDefaults.standard
        guard let raw = defaults.string(forKey: "designPreview") else { return nil }
        let parts = raw.split(separator: "-")
        guard parts.count >= 2, let direction = DesignDirection(rawValue: String(parts[0])) else { return nil }
        return DesignPreviewRequest(
            direction: direction,
            section: parts[1] == "map" ? .map : .boroughs,
            replay: parts.count > 2 && parts[2] == "replay",
            style: defaults.string(forKey: "mapStyle").flatMap(MapStyle.init) ?? .veil,
            zoom: defaults.string(forKey: "mapZoom").flatMap(DesignMapView.Zoom.init) ?? .neighborhood,
            locateBorough: defaults.string(forKey: "boroughFrom") == "located",
            oneWalkOnly: defaults.string(forKey: "mapData") == "lastWalk")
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
                                      boroughID: request.locateBorough
                                        ? nil : data.busiestBorough?.id,
                                      replay: request.replay,
                                      style: request.style,
                                      zoom: request.zoom,
                                      oneWalkOnly: request.oneWalkOnly),
                         data: data,
                         coverage: testMode.coverage,
                         isRecording: recorder.isRunning,
                         close: {})
            .onAppear { data.reload(from: testMode.store.context) }
    }
}

#endif

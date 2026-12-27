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
        var zoom: DesignMapView.Zoom = .neighborhood
        var oneWalkOnly: Bool = false
        var newUser: Bool = false
        var realHistory: Bool = false
        var id: String {
            direction.rawValue + section.rawValue + (boroughID ?? "-")
                + zoom.rawValue + (replay ? "+" : "")
                + (realHistory ? "@" : "") + (newUser ? "0" : "")
        }
    }

    @State private var zoom: DesignMapView.Zoom = .neighborhood
    /// Draws your own recorded walks instead of the preset. Read-only: see
    /// `RealHistory`. Off every launch, deliberately — it is a thing you
    /// ask for, not a mode to be left in.
    @State private var realHistory = false

    private var selectedBorough: String {
        boroughID ?? data.busiestBorough?.id ?? "brooklyn"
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
                Toggle("Draw my own walks", isOn: $realHistory)
                    .disabled(!RealHistory.exists)
                    .accessibilityIdentifier("realHistoryToggle")
            } header: {
                Text("My history")
            } footer: {
                Text(RealHistory.exists
                     ? "Opens your real database read-only — SwiftData refuses writes to it — so the two explored layers can be judged on walks you actually took. Nothing is changed, and nothing leaves the phone. Don't screenshot it into the repo."
                     : "Nothing recorded on this device yet.")
            }

            Section {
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
                                      boroughID: selectedBorough,  zoom: zoom,
                                      realHistory: realHistory)
                    }
                    .accessibilityIdentifier("\(direction.rawValue)-map")
                    if direction == .enamel {
                        Button("Map, painting the last walk in") {
                            shown = Shown(direction: direction, section: .map,
                                          boroughID: selectedBorough, replay: true,
                                           zoom: zoom)
                        }
                        .accessibilityIdentifier("\(direction.rawValue)-replay")
                    }
                    Button("Settings") {
                        shown = Shown(direction: direction, section: .settings,
                                      boroughID: selectedBorough,  zoom: zoom,
                                      realHistory: realHistory)
                    }
                    .accessibilityIdentifier("\(direction.rawValue)-settings")
                    Button("Onboarding") {
                        shown = Shown(direction: direction, section: .onboarding,
                                      boroughID: selectedBorough,  zoom: zoom)
                    }
                    .accessibilityIdentifier("\(direction.rawValue)-onboarding")
                    Button("You") {
                        shown = Shown(direction: direction, section: .you,
                                      boroughID: selectedBorough,  zoom: zoom,
                                      realHistory: realHistory)
                    }
                    .accessibilityIdentifier("\(direction.rawValue)-you")
                    Button("Borough page") {
                        shown = Shown(direction: direction, section: .boroughs,
                                      boroughID: selectedBorough,  zoom: zoom,
                                      realHistory: realHistory)
                    }
                    .accessibilityIdentifier("\(direction.rawValue)-borough")
                    if direction == .enamel {
                        Button("Borough page, as it opens on the phone") {
                            shown = Shown(direction: direction, section: .boroughs,
                                          boroughID: nil,  zoom: zoom)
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
            DesignScreenHost(shown: shown, data: data,
                             isRecording: recorder.isRunning) {
                self.shown = nil
                // Your own history must not outlive the preview that asked
                // for it: put the test data back the moment it closes.
                data.reload(from: testMode.store.context)
                RealHistory.close()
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
    let isRecording: Bool
    let close: () -> Void
    /// Holds everything but the last walk, until the last walk is added.
    @State private var replay: CoverageModel?
    /// The walked lines the map draws. One object for the life of the
    /// screen, swapped only when the replay hands over a different set of
    /// ground.
    @State private var soft: SoftOverlay?
    @State private var located = CurrentBorough()
    /// Set when the chooser has been used, or the plate tapped to go back.
    @State private var chosen: String??
    @State private var showingSettings = false
    @State private var railSection = EnamelSection.map

    /// The one outing on its own, counted the same way the lifetime
    /// figures are.
    private var walkSummary: ExploredSummary {
        var summary = ExploredSummary()
        summary.hexagons = data.lastWalk.cells.count
        summary.firstDay = data.lastWalk.start
        summary.daysWithNewGround = 1
        return summary
    }

    /// Which borough the page is on: the one asked for, the one the phone
    /// says it is in, or none at all, which opens the chooser.
    private var boroughID: String? {
        if let chosen { return chosen }
        if let asked = shown.boroughID { return asked }
        if case let .inside(id) = located.place { return id }
        return nil
    }

    private var progress: ExploredProgress.BoroughProgress? {
        boroughID.flatMap { data.borough($0) }
    }

    /// Coverage built from the data this preview is showing — the preset,
    /// your own history, or nothing at all — so the hexagons and the lines
    /// always come from the same place. Built once and held, because a
    /// `CoverageModel` owns the overlay the map is drawing.
    @State private var own: CoverageModel?

    /// What the map draws: this preview's own coverage, or the replay.
    private var shownCoverage: CoverageModel { replay ?? own ?? CoverageModel(cells: []) }

    var body: some View {
        content
            .sheet(isPresented: $showingSettings) { settings }
            .onAppear { located.resolve() }
            .task(id: shown.id + (shown.realHistory ? "@real" : "")) {
                if shown.realHistory, let real = RealHistory.context() {
                    data.reload(from: real)
                }
                // The store is read on appear, which can land after this
                // does; wait for it rather than drawing an empty map.
                var waited = 0
                while !data.isLoaded, waited < 80, !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    waited += 1
                }
                let mine = CoverageModel(cells: data.allCells)
                own = mine
                guard shown.replay else {
                    if shown.oneWalkOnly {
                        // One real outing on its own, so it can be looked
                        // for at city scale, and nothing else.
                        soft = SoftOverlay(lines: data.lastWalk.routes)
                    } else {
                        soft = SoftOverlay(lines: data.routes)
                    }
                    return
                }
                guard !data.replayCells.isEmpty else { return }

                // Loops, so the animation can be watched more than once
                // without relaunching. This is the preview harness; the real
                // map paints new ground in once, as you walk it.
                while !Task.isCancelled {
                    let held = CoverageModel(cells: data.restCells)
                    let overlay = SoftOverlay(lines: data.restRoutes)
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
                EnamelMapScreen(section: $railSection,
                                summary: shown.oneWalkOnly ? walkSummary : data.summary,
                                routes: WalkedRoutes(showing: soft),
                                isRecording: isRecording,
                                region: shown.zoom.region)
            } else {
                Color(light: 0xF2EFE6, dark: 0x0B100E).ignoresSafeArea()
            }
        case (.enamel, .you):
            EnamelYouScreen(section: $railSection, summary: data.summary,
                            openSettings: { showingSettings = true },
                            progress: data.progress)
        case (.enamel, .settings):
            settings
        case (.enamel, .onboarding):
            EnamelOnboardingPage(step: .location, page: 2, pages: 4,
                                 primary: "Allow location access", secondary: "Not now")
        case (.enamel, _):
            if let progress {
                EnamelBoroughScreen(progress: progress,
                                    cells: data.cellsByBorough[progress.id] ?? [],
                                    lines: data.routesByBorough[progress.id] ?? [],
                                    outlines: CityGeography.shared.map { geography in
                                        geography.areas
                                            .filter { $0.boroughCode == progress.borough.code }
                                            .flatMap(\.rings)
                                    } ?? [],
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
        }
    }

    /// Settings, with whatever the running app can actually tell us. No
    /// invented rows: an unknown is an em dash.
    private var settings: some View {
        EnamelSettingsScreen(
            isRecording: .constant(isRecording),
            locationState: "—",
            motionState: "—",
            needsPermission: false,
            fixesToday: 0,
            metresToday: data.lastWalk.metres,
            hexagons: data.totalCells,
            log: [],
            version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
            close: { showingSettings = false })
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
///     -designPreview enamel-borough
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
    var zoom: DesignMapView.Zoom = .neighborhood
    var locateBorough = false
    /// Shows only the most recent stretch of walking, to see whether one
    /// short walk can be found at city scale.
    var oneWalkOnly = false
    /// Draws nothing explored, for seeing what a first launch looks like.
    var newUser = false
    /// Draws your own recorded walks instead of a preset. Read-only.
    var realHistory = false

    static func fromDefaults() -> DesignPreviewRequest? {
        let defaults = UserDefaults.standard
        guard let raw = defaults.string(forKey: "designPreview") else { return nil }
        let parts = raw.split(separator: "-")
        guard parts.count >= 2, let direction = DesignDirection(rawValue: String(parts[0])) else { return nil }
        return DesignPreviewRequest(
            direction: direction,
            section: PreviewSection(rawValue: String(parts[1])) ?? .map,
            replay: parts.count > 2 && parts[2] == "replay",
            zoom: defaults.string(forKey: "mapZoom").flatMap(DesignMapView.Zoom.init) ?? .neighborhood,
            locateBorough: defaults.string(forKey: "boroughFrom") == "located",
            oneWalkOnly: defaults.string(forKey: "mapData") == "lastWalk",
            newUser: defaults.string(forKey: "mapData") == "none",
            realHistory: defaults.bool(forKey: "realHistory"))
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
                                      zoom: request.zoom,
                                      oneWalkOnly: request.oneWalkOnly,
                                      newUser: request.newUser,
                                      realHistory: request.realHistory),
                         data: data,
                         isRecording: recorder.isRunning,
                         close: {})
            .onAppear {
                // Your own history when asked for, the preset otherwise.
                // `RealHistory` can only read; see the note on it.
                if request.newUser {
                    data.clear()
                } else if request.realHistory, let real = RealHistory.context() {
                    data.reload(from: real)
                } else {
                    data.reload(from: testMode.store.context)
                }
            }
    }
}

#endif

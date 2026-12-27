import ReachCore
import SwiftData
import SwiftUI
import os

/// The app, in Enamel: Map and You on the rail, Settings behind You.
///
/// No system tab bar. The rail is the navigation, and it sits on the map
/// rather than under it, because the map is the thing worth all the room.
struct EnamelApp: View {
    @Environment(CoverageModel.self) private var coverage
    @Environment(LocationRecorder.self) private var recorder
    @Environment(Permissions.self) private var permissions
    @Environment(\.modelContext) private var context
    #if DEBUG
    @Environment(TestModeController.self) private var testMode
    #endif

    let routes: WalkedRoutes
    #if DEBUG
    /// Test mode's own lines, built the first time it is switched on. The
    /// real ones are kept, so turning test mode off shows your own map
    /// again without reloading it.
    @State private var testRoutes: WalkedRoutes?
    /// Which version of the test store `testRoutes` was built from.
    @State private var shownTestData = -1
    #endif

    @State private var section = EnamelSection.map
    @State private var showingSettings = false
    @State private var summary = ExploredSummary()
    /// Where you have been, against the city's own boundaries.
    ///
    /// Counted but not shown. The boundaries are real; what is counted
    /// against them is still hexagons, and hexagons are about to stop
    /// being what the map draws. Showing a borough percentage now would
    /// mean showing a number the map no longer agrees with. The borough
    /// pages are written and waiting behind the design preview.
    @State private var progress: ExploredProgress?

    /// The walking, laid onto the streets it was walked on, and the fog
    /// lifted from it. Built in the background from the recorded fixes,
    /// which are only ever read.
    @State private var clearing = Clearing(openings: [])
    @State private var snapped: SnappedWalking = .nothing
    /// Which data the walking on screen was built from, or nothing if the
    /// map has not been drawn yet. Not a flag: switching test mode on and
    /// off has to count as "nothing on screen" too.
    @State private var shownDataset: String?
    /// Decides when the snapper runs and whose answers are kept.
    @State private var queue = SnapQueue()
    @State private var snapper: SnappedStore?
    /// Ticks while the app is on screen and recording, so the map follows
    /// the walk by the clock and not only when a new hexagon is reached.
    /// On streets already walked there is no new hexagon for an hour.
    @State private var liveTick = 0
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG
    /// Which of the three fog strengths to draw, so they can be compared
    /// rather than argued about. Debug only; the app ships with medium.
    @State private var fogStrength = FogPaint.Strength.medium
    /// Draws the raw line of fixes instead of the fog, for a before and
    /// after.
    @State private var showsRawTrack = false
    /// Opens a screen straight from a launch argument, for taking
    /// screenshots on a machine with no Simulator.app to tap in. Debug
    /// builds only; it chooses a screen and changes nothing else.
    @State private var openedFromLaunch = false
    #endif

    /// What the screens draw. Test mode swaps the whole dataset — lines
    /// and figures together — so nothing on screen is half one and half
    /// the other.
    private var shownRoutes: WalkedRoutes {
        #if DEBUG
        if testMode.isOn, let testRoutes { return testRoutes }
        #endif
        return routes
    }

    var body: some View {
        content
            .sheet(isPresented: $showingSettings) {
                // The same count the map is showing, so test mode cannot
                // put a test figure on one screen and a real one on the
                // next. Today's rows stay real either way: they are about
                // the recorder, which never stops.
                EnamelSettingsHost(hexagons: summary.hexagons,
                                   close: { showingSettings = false })
            }
            // Recounted whenever new ground is reached. Counting is one
            // pass over the stored cells, which is cheap next to drawing
            // them, and it keeps the figures honest without a second copy
            // of the truth to keep in step.
            .task(id: reloadKey) {
                recount()
                // Then the slow half: laying the walking onto the streets.
                // The figures are up before it starts, and the map fills
                // in when it arrives.
                await snapInBackground()
            }
            // While a walk is happening and the app is being looked at, the
            // map keeps up with it by the clock. New ground alone is not
            // enough: walk down your own street and no new hexagon is
            // reached all day, and the line would simply stop.
            .task(id: "\(scenePhase == .active)-\(recorder.isRunning)") {
                guard scenePhase == .active, recorder.isRunning else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(4))
                    guard !Task.isCancelled else { return }
                    liveTick += 1
                    // Anything the recorder is still holding goes into the
                    // store first, or the last few seconds of the walk are
                    // not there to be snapped. This is the recorder's own
                    // method and writes nothing new.
                    recorder.flush()
                    await snapInBackground()
                }
            }
            #if DEBUG
            .task(id: "\(fogStrength)-\(showsRawTrack)") {
                // Launch arguments, so the three strengths and the before
                // and after can be photographed without anything to tap.
                if let named = UserDefaults.standard.string(forKey: "fog"),
                   let strength = FogPaint.Strength(rawValue: named) {
                    fogStrength = strength
                }
                if UserDefaults.standard.bool(forKey: "rawTrack") { showsRawTrack = true }
            }
            .task {
                guard !openedFromLaunch else { return }
                openedFromLaunch = true
                switch UserDefaults.standard.string(forKey: "openSection") {
                case "you": section = .you
                case "settings": showingSettings = true
                default: break
                }
            }
            #endif
    }

    /// Changes whenever new ground is reached, or test mode is switched.
    private var reloadKey: String {
        #if DEBUG
        return "\(coverage.revision)-\(testMode.isOn)-\(testMode.cellCount)"
            + "-\(testMode.dataRevision)-\(scenePhase == .active)"
        #else
        return "\(coverage.revision)-\(scenePhase == .active)"
        #endif
    }

    /// Which set of data a run of the snapper belongs to. If this changes
    /// while a run is in flight, the answer it comes back with is about a
    /// store that is no longer on screen and is thrown away.
    private var dataset: String {
        #if DEBUG
        return "\(testMode.isOn)-\(testMode.dataRevision)"
        #else
        return "live"
        #endif
    }

    /// Counting is one pass over the stored cells, which is cheap next to
    /// drawing them, and it keeps the figures honest without a second copy
    /// of the truth to keep in step.
    private func recount() {
        let geography = CityGeography.shared
        #if DEBUG
        if testMode.isOn {
            let built = ExploredSummary.buildWithProgress(from: testMode.store.context,
                                                          geography: geography)
            summary = built.summary
            progress = built.progress
            shownCells = ExploredSummary.cells(from: testMode.store.context)
            // Rebuilt, not reloaded, whenever the test store's contents
            // change: clearing it replaces the store object, so a model
            // built against the old one would poll a store nothing writes
            // to any more and show a map from the last preset.
            if testRoutes == nil || shownTestData != testMode.dataRevision {
                shownTestData = testMode.dataRevision
                let routes = WalkedRoutes(container: testMode.container,
                                          store: testMode.store)
                testRoutes = routes
                Task { await routes.load() }
            }
            return
        }
        #endif
        let built = ExploredSummary.buildWithProgress(from: context, geography: geography)
        summary = built.summary
        progress = built.progress
        shownCells = ExploredSummary.cells(from: context)
    }

    @ViewBuilder
    private var content: some View {
        switch section {
        case .map:
            EnamelMapScreen(section: $section,
                            summary: summary,
                            routes: shownRoutes,
                            isRecording: recorder.isRunning,
                            canFindMe: permissions.hasAnyLocation,
                            clearing: clearing,
                            snapped: snapped,
                            fogStrength: shownFogStrength,
                            showsRawTrack: shownRawTrack)
        case .you:
            EnamelYouScreen(section: $section,
                            summary: summary,
                            openSettings: { showingSettings = true })
        }
    }

    /// The explored cells behind whichever dataset is on screen.
    @State private var shownCells: [H3Cell] = []

    private var shownFogStrength: FogPaint.Strength {
        #if DEBUG
        return fogStrength
        #else
        return .medium
        #endif
    }

    private var shownRawTrack: Bool {
        #if DEBUG
        return showsRawTrack
        #else
        return false
        #endif
    }

    /// Lays the walking onto the streets.
    ///
    /// The fixes are read here, on the main thread, because that is where
    /// SwiftData lives — and reading is the only thing anything does to
    /// them. Everything after that is plain numbers, so the matching, which
    /// is a minute's work for a year of walking the first time and nothing
    /// at all afterwards, happens away from the thread that draws the map.
    private func snapInBackground() async {
        // Only while the app is being looked at. iOS wakes it in the
        // background to record a fix, and reading forty-three megabytes of
        // street map to draw a map nobody is looking at is how a walking
        // app becomes the reason somebody's phone is flat.
        guard scenePhase == .active else { return }
        let runningFor = dataset
        guard queue.begin(dataset: runningFor) else { return }

        #if DEBUG
        let context = testMode.isOn ? testMode.store.context : self.context
        let name = testMode.isOn ? "SnappedTest.bin" : "Snapped.bin"
        #else
        let context = self.context
        let name = "Snapped.bin"
        #endif

        // Whether there is already something on the map for this data. If
        // there is not — a cold launch, or test mode just changed — the
        // result has to be built even when no new fix has arrived, because
        // otherwise the map stays empty with a perfectly good answer
        // sitting in the cache. `snapped` is not an optional, so asking
        // whether it is nil is always yes, which is how a cold launch came
        // to show no walking at all.
        let haveResult = shownDataset == runningFor
        let result = await Task.detached(priority: .userInitiated) { () -> SnappedWalking? in
            guard let network = CityNetwork.load() else { return nil }
            let store = await SnappedStore(network: network,
                                           directory: URL.applicationSupportDirectory,
                                           name: name)
            guard let store else { return nil }
            let mark = await Self.fingerprint(of: context)
            store.reconcile(with: mark, networkSize: CityNetwork.size)
            let since = store.start(networkSize: CityNetwork.size)
            // Fetched on the main actor because that is where SwiftData
            // lives, but only the payloads cross over — bytes, not objects
            // — and the decoding happens here, off the main thread. A year
            // of walking is fifty thousand fixes, and unpacking those where
            // the map is drawn is a visible stutter every few seconds.
            let payloads = await Self.payloads(from: context, since: since)
            var samples: [LocationSample] = []
            for payload in payloads {
                samples.append(contentsOf: (try? PointCodec.decode(payload)) ?? [])
            }
            // If nothing has arrived since last time, the answer is the
            // one already on screen, and building it again would be work
            // for nothing — which, every four seconds for a whole walk, is
            // a measurable part of somebody's battery.
            let changed = store.add(samples, since: since, networkSize: CityNetwork.size,
                                    fingerprint: mark)
            guard changed || !haveResult else { return nil }
            let openings = store.explored.openings()
            return SnappedWalking(clearing: Clearing(openings: openings),
                                  squareMetres: store.explored.squareMetres,
                                  metresWalked: store.explored.metresWalked,
                                  blocksFilled: store.explored.blocksFilled)
        }.value

        // If the data changed underneath — test mode switched on or off, a
        // preset rebuilt — this answer is about a store nobody is looking
        // at any more.
        if queue.accepts(dataset: runningFor, now: dataset), let result {
            clearing = result.clearing
            snapped = result
            shownDataset = runningFor
        }
        let owed = queue.wantsAnother
        queue.finish()
        if owed { await snapInBackground() }
    }

    /// How the recorded fixes look from outside, so a cache can tell
    /// whether they are still the ones it was built from. A read, and the
    /// cheapest one there is.
    /// A count and one row, not the lot. The first version fetched every
    /// batch — a year of them — on the main thread, every time a new
    /// hexagon was reached, to find out two numbers.
    @MainActor
    private static func fingerprint(of context: ModelContext) -> SnappedStore.Fingerprint {
        let count = (try? context.fetchCount(FetchDescriptor<PointBatch>())) ?? 0
        var first = FetchDescriptor<PointBatch>(sortBy: [SortDescriptor(\.start)])
        first.fetchLimit = 1
        first.propertiesToFetch = [\.start]
        let earliest = (try? context.fetch(first))?.first
        return SnappedStore.Fingerprint(
            batches: count,
            firstFix: earliest?.start.timeIntervalSince1970 ?? 0)
    }

    /// The stored payloads after a date, and nothing else: no decoding on
    /// the main thread.
    @MainActor
    private static func payloads(from context: ModelContext, since: Date) -> [Data] {
        let descriptor = FetchDescriptor<PointBatch>(
            predicate: #Predicate { $0.end > since },
            sortBy: [SortDescriptor(\.start)])
        return ((try? context.fetch(descriptor)) ?? []).map(\.payload)
    }

    /// Every recorded fix after a date, decoded. A read and nothing else.
    @MainActor
    private static func fixes(from context: ModelContext, since: Date) -> [LocationSample] {
        let descriptor = FetchDescriptor<PointBatch>(
            predicate: #Predicate { $0.end > since },
            sortBy: [SortDescriptor(\.start)])
        let batches = (try? context.fetch(descriptor)) ?? []
        var samples: [LocationSample] = []
        for batch in batches {
            samples.append(contentsOf: (try? PointCodec.decode(batch.payload)) ?? [])
        }
        return samples
    }

}

/// Settings with the running app's own state in it: the recording switch,
/// the permissions, the live recorder rows, today's figures and the whole
/// battery log. Nothing is estimated — anything unknown is an em dash.
struct EnamelSettingsHost: View {
    @Environment(CoverageModel.self) private var coverage
    @Environment(LocationRecorder.self) private var recorder
    @Environment(Permissions.self) private var permissions
    @Environment(\.modelContext) private var context
    #if DEBUG
    @Environment(TestModeController.self) private var testMode
    @State private var versionTaps = 0
    @State private var askingForCode = false
    @State private var code = ""
    @State private var codeWasWrong = false
    #endif
    let hexagons: Int
    let close: () -> Void

    @State private var today = TodayStats()
    @State private var log: [EnamelSettingsScreen.Entry] = []
    @State private var showingTrack = false
    #if DEBUG
    @State private var showingTestMode = false
    #endif

    /// How much of the battery log to show. The Recording tab showed 300
    /// and that is the floor: a day of walking with the GPS waking and
    /// sleeping writes a few hundred lines, and a log that stops before
    /// the morning cannot answer what the log is for.
    static let logLimit = 500

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }

    var body: some View {
        screen
            .task { reload() }
            .sheet(isPresented: $showingTrack) {
                NavigationStack {
                    TrackMapView(samples: today.samples)
                        .navigationTitle("Today's raw track")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showingTrack = false }
                            }
                        }
                }
            }
            #if DEBUG
            .sheet(isPresented: $showingTestMode) {
                NavigationStack {
                    TestModeScreen()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showingTestMode = false }
                            }
                        }
                }
            }
            .alert("Code", isPresented: $askingForCode) {
                TextField("Code", text: $code)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                Button("Unlock") {
                    codeWasWrong = !testMode.unlock(withCode: code)
                    code = ""
                }
                Button("Cancel", role: .cancel) { code = "" }
            } message: {
                Text(codeWasWrong ? "That isn't it. Try again." : "Enter the test mode code.")
            }
            #endif
    }

    private var screen: some View {
        EnamelSettingsScreen(
            isRecording: Binding(get: { recorder.isEnabled },
                                 set: { recorder.setEnabled($0) }),
            locationState: permissions.locationDescription,
            motionState: permissions.motionDescription,
            needsPermission: !permissions.hasAlways || !permissions.isMotionDecided,
            now: EnamelSettingsScreen.Now(
                state: stateText,
                profile: recorder.profile == .onFoot ? "On foot" : "Vehicle",
                motion: recorder.lastMotion.rawValue.capitalized,
                lastFix: lastFixText),
            fixesToday: today.fixes,
            metresToday: today.metres,
            hexagons: hexagons,
            log: log,
            version: version,
            openPermissions: { permissions.openSettings() },
            requestLocation: permissions.hasAlways || permissions.isLocationBlocked
                ? nil : { permissions.requestLocation() },
            close: close,
            tapVersion: tapVersion,
            testMode: testModeRow,
            todaysTrack: trackRow)
    }

    // MARK: Today

    private func reload() {
        // The same figures the Recording tab showed, counted the same way:
        // legs between closely spaced fixes only, so a gap in the
        // recording does not add distance nobody walked.
        today = TodayStats(samples: AppServices.shared.store
            .samples(since: Calendar.autoupdatingCurrent.startOfDay(for: .now)))

        var descriptor = FetchDescriptor<RecorderLogEntry>(
            sortBy: [SortDescriptor(\.date, order: .reverse)])
        descriptor.fetchLimit = Self.logLimit
        let entries = (try? context.fetch(descriptor)) ?? []
        log = entries.prefix(Self.logLimit).enumerated().map { index, entry in
            EnamelSettingsScreen.Entry(id: index, kind: entry.kind, message: entry.message,
                                       date: entry.date, battery: entry.battery)
        }
    }

    private var stateText: String {
        guard recorder.isRunning else { return recorder.isEnabled ? "Starting" : "Off" }
        switch recorder.mode {
        case .off: return "Off"
        case .moving: return "Recording"
        case .stationary: return "Paused, you're still"
        }
    }

    private var lastFixText: String {
        guard let sample = recorder.lastSample else { return "—" }
        return Date(timeIntervalSince1970: sample.timestamp)
            .formatted(.dateTime.hour().minute().second())
    }

    // MARK: The debug-only parts

    private var trackRow: AnyView? {
        guard !today.samples.isEmpty else { return nil }
        return AnyView(SettingsRowButton(name: "Today's raw track",
                                         value: "\(today.fixes) fixes") {
            showingTrack = true
        })
    }

    private func tapVersion() {
        #if DEBUG
        guard !testMode.isUnlocked else { return }
        versionTaps += 1
        guard versionTaps >= 7 else { return }
        versionTaps = 0
        codeWasWrong = false
        askingForCode = true
        #endif
    }

    private var testModeRow: AnyView? {
        #if DEBUG
        guard testMode.isUnlocked else { return nil }
        return AnyView(SettingsRowButton(name: "Test mode",
                                         value: testMode.isOn ? "On" : "Off") {
            showingTestMode = true
        })
        #else
        // Nothing to return: in a Release build the whole of test mode is
        // compiled out, so there is no row and no way to ask for one.
        return nil
        #endif
    }
}

/// A settings row you can press, drawn like the rest of them.
struct SettingsRowButton: View {
    let name: String
    let value: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(name)
                        .font(ReachFont.body(16))
                        .foregroundStyle(Palette.enamel.ink)
                    Spacer(minLength: 8)
                    Text(value)
                        .font(ReachFont.display(DesignDirection.enamel, size: 16, relativeTo: .body))
                        .foregroundStyle(Palette.enamel.inkDim)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Palette.enamel.inkDim)
                }
                .padding(.vertical, 11)
                Rectangle().fill(Palette.enamel.hairline).frame(height: 0.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

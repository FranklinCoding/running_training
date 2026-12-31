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
    #if DEBUG
    @State private var showingWhy = false
    #endif
    /// The quiet door to the gap questions. No notification, no prompt and
    /// no badge: it waits in the page about you to be opened.
    @State private var showingFixGaps = false
    @State private var summary = ExploredSummary()
    /// Where you have been, against the city's own boundaries.
    ///
    /// Counted but not shown. The boundaries are real; what is counted
    /// against them is still hexagons, and hexagons are about to stop
    /// being what the map draws. Showing a borough percentage now would
    /// mean showing a number the map no longer agrees with. The borough
    /// pages are written and waiting behind the design preview.
    /// Gone: the figures used to be counted from the stored hexagons, and
    /// now they are measured from the ground the map actually opens. They
    /// arrive with the snapping, in `snapped.progress`, so that the
    /// percentages and the picture are one answer rather than two that
    /// have to be kept in step.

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
    /// Holds the street map and the snapping between updates, off the
    /// main thread.
    @State private var engine = SnapEngine()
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
                                   walkedMetres: snapped.metresWalked,
                                   close: { showingSettings = false })
            }
            #if DEBUG
            .sheet(isPresented: $showingWhy) {
                NavigationStack { WhyScreen() }
            }
            #endif
            .sheet(isPresented: $showingFixGaps) {
                EnamelFixGapsScreen(
                    model: FixGapsModel(gaps: gapsNow),
                    close: {
                        showingFixGaps = false
                        // An answer counts, so the map and the figures have
                        // to be told. Nothing here touches the stored
                        // fixes, so this is a redraw rather than a rebuild.
                        Task { await reconsiderAfterAnswers() }
                    })
            }
            // Recounted whenever new ground is reached. Counting is one
            // pass over the stored cells, which is cheap next to drawing
            // them, and it keeps the figures honest without a second copy
            // of the truth to keep in step.
            .task(id: reloadKey) {
                // Not in the background. The key carries the scene phase,
                // so leaving the app restarts this task — and counting
                // reloads the boundaries and the stored cells that going
                // to the background has just given back, which is the one
                // moment the app can least afford to be holding them.
                guard scenePhase != .background else { return }
                // The first thing on screen is the first thing that needs
                // the stored hexagons, and this task is the gate: it does
                // not run in the background, so a relaunch for a location
                // event never reaches it.
                coverage.ready()
                recount()
                // Before anything slow: copy what the phone remembers
                // about the gaps. iOS forgets after about a week, so this
                // is the one piece of work that cannot wait for a better
                // moment. It needs no network and no map.
                // The activity history first: it is the part iOS forgets.
                // A week after a drive there is no way left to know it was
                // a drive, and a rebuilt map would light the road again.
                await AppServices.shared.activity.backfill()
                // And the step counts for the spells it has just settled.
                // iOS forgets these on the same week-long clock, and they
                // are what tells a real short walk between two rides from a
                // phone calling slow traffic "walking".
                await AppServices.shared.activity.countSteps()
                // With the activity history as good as it is going to get,
                // the hexagons can be recomputed from the fixes. Only on a
                // rules change, and only over real recorded data: a test
                // preset writes its cells deliberately.
                #if DEBUG
                let overRealData = !testMode.isOn
                #else
                let overRealData = true
                #endif
                // Late evidence is about time already judged, so both the
                // streets and the hexagons have to look at it again.
                let activity = AppServices.shared.activity
                let changed = activity.earliestEvidenceChange
                if let changed {
                    await engine.reconsider(from: changed)
                    activity.forgetEvidenceChange()
                }
                if overRealData, HexagonRebuild.isNeeded() || changed != nil {
                    // The reading and the tracing happen off this thread;
                    // only the swap comes back here. And the figures on
                    // screen were worked out before any of it, so they are
                    // counted again once the summary underneath has moved.
                    let rebuilt = await HexagonRebuild(store: AppServices.shared.store,
                                                       history: activity).run()
                    if rebuilt { recount() }
                }
                await AppServices.shared.gaps.keepWhatIsStillRemembered()
                // Then the slow half: laying the walking onto the streets.
                // The figures are up before it starts, and the map fills
                // in when it arrives.
                await snapInBackground()
                // And last, because nobody is waiting for it: work out
                // what the kept evidence says about each gap. The snapping
                // engine does the part that needs the street network,
                // because it is the only thing that should ever hold it.
                // Both of these reach the street network, so neither may
                // start once the app has been left. The task is cancelled
                // when the scene phase changes, but cancellation is only
                // noticed where something looks for it, and the work
                // below is a long synchronous search that does not.
                guard !Task.isCancelled, scenePhase != .background else { return }
                await EnamelSettingsHost.decideTheGaps()
                guard !Task.isCancelled, scenePhase != .background else { return }
                // And the lines of answers already given, laid out in
                // walking order. Nothing happens once they all are.
                await EnamelSettingsHost.relineYourAnswers(gapsNow)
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
                    // The fixes the recorder is still holding are read
                    // where they are, not written out first. Flushing here
                    // saved a batch of a handful of points every four
                    // seconds for as long as the map was open, so the same
                    // walk was stored differently depending on whether
                    // anybody was watching it.
                    await snapInBackground()
                }
            }
            // Off screen, everything the map needed goes. iOS keeps
            // waking this app to write down a fix, and an app sitting on a
            // forty-three megabyte street map and a few thousand drawn
            // shapes it is not drawing is an app iOS closes first — which,
            // for a walking app, means losing the rest of the walk. All of
            // it is read back or worked out again in a few seconds.
            .task(id: scenePhase == .active) {
                // Back on screen. Said here rather than wherever snapping
                // next happens to start, because the flag means "they have
                // left", and only their return should clear it.
                guard scenePhase == .active else { return }
                SnapEngine.cameBack()
                MemoryWatch.Stalls.shared.start()
                AppServices.shared.store.log(
                    "back", "On screen at \(MemoryWatch.said)", battery: nil,
                    important: true)
            }
            .task(id: scenePhase == .background) {
                guard scenePhase == .background else { return }
                // Written down before anything is torn down, and again when
                // the teardown is over. Twice the app has been left and then
                // ended, and the log could not say whether leaving it had
                // finished: there was no line for it at all, so the last
                // thing on record was whatever the launch had got to. These
                // two lines bracket the one piece of work that happens on
                // the way out, so the next time it ends here the log says
                // how far it reached and how long it had taken.
                let leftAt = Date()
                // First, and without waiting for anything: tell the engine
                // to stop. This does not enter the actor, so it cannot
                // queue behind the run it is trying to stop — which is what
                // made leaving the app take seconds.
                let exit = SnapEngine.standDown()
                // The footprint goes in the line, because the question
                // the log could never answer was how much the app was
                // holding when iOS looked at it. A jetsam snapshot shows
                // Reach suspended with hundreds of megabytes and no way
                // to tell which screen left them there.
                AppServices.shared.store.log(
                    "left", "Left the app at \(MemoryWatch.said); letting the map go",
                    battery: nil, important: true)
                clearing = Clearing(openings: [])
                snapped = .nothing
                shownDataset = nil
                shownCells = []
                // The boundaries and the openable figures go before the
                // engine, because they can go at once. Giving back what can
                // be given back immediately should not wait on whatever
                // the engine is in the middle of.
                CityGeography.unload()
                CityOpenable.unload()
                AppServices.shared.store.log(
                    "left", String(format: "Boundaries let go in %.1f s",
                                   Date().timeIntervalSince(leftAt)),
                    battery: nil, important: true)
                // And the engine when it can be. Waiting for it here is
                // what made leaving the app slow: entering the actor means
                // queueing behind whatever it is doing, and matching a walk
                // is a long piece of straight synchronous work with no
                // moment in it to be interrupted. It has been told to stand
                // down and it will let go when it reaches a point where it
                // can; how long that took is written down, because that is
                // the number worth knowing the next time the app is ended
                // on the way out.
                Task { @MainActor in
                    let letGo = await engine.release(onExit: exit)
                    AppServices.shared.store.log(
                        "left",
                        letGo
                            ? String(format: "Snapping let go %.1f s after leaving, at %@",
                                     Date().timeIntervalSince(leftAt), MemoryWatch.said)
                            : "Snapping kept; back on screen before it had its turn",
                        battery: nil, important: true)
                }
                // What it settles at. Letting go is not instant — MapKit
                // gives its tiles back on its own schedule — so one
                // reading at the moment of leaving says little. The later
                // marks only arrive while something is keeping the app
                // awake, which while recording is the location session
                // and otherwise is iOS's few seconds of grace; a mark
                // that is missing from the log is itself the answer.
                Task { @MainActor in
                    for mark in [5.0, 30.0, 120.0] {
                        try? await Task.sleep(for: .seconds(mark - (mark == 5 ? 0 : 
                            mark == 30 ? 5 : 30)))
                        guard scenePhase == .background else { return }
                        AppServices.shared.store.log(
                            "left", String(format: "%.0f s after leaving: %@",
                                           mark, MemoryWatch.said),
                            battery: nil, important: true)
                        #if DEBUG
                        MemoryRun.mark("\(Int(mark)) s after leaving")
                        #endif
                    }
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
                case "boroughs":
                    section = .boroughs
                    // So a screenshot can be taken of a particular borough
                    // page on a simulator, which is nowhere near New York
                    // and would otherwise only ever show the chooser.
                    if let named = UserDefaults.standard.string(forKey: "borough") {
                        chosenBorough = named
                    }
                case "settings": showingSettings = true
                case "memory":
                    // Debug only: walks the app through the points memory
                    // is worth measuring at and prints each one.
                    MemoryWatch.Stalls.shared.start()
                    MemoryRun.mark("launched")
                    Task { @MainActor in
                        await MemoryRun.run { showingFixGaps = true }
                    }
                case "why":
                    // Straight to the "Why?" screen, so it can be
                    // photographed without tapping down three levels of a
                    // Form on a simulator. Debug only, like the screen.
                    showingWhy = true
                case "fixGaps":
                    section = .you
                    showingFixGaps = true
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

    /// The gap keeper for whichever history is on screen.
    ///
    /// In test mode that is the test store's, so the questions can be seen
    /// and answered over generated walks rather than only over a real one.
    @MainActor
    private var gapsNow: GapKeeper {
        #if DEBUG
        if testMode.isOn { return testMode.gaps }
        #endif
        return AppServices.shared.gaps
    }

    /// The gaps that have been decided, as routes ready to draw and count.
    ///
    /// Not gated on `GapDrawing.isOn` here. That switch governs automatic
    /// guessing, which is off; a route somebody confirmed or drew is not a
    /// guess and counts whatever the switch says. `decidedStretches` draws
    /// that line per record, and gating the call as well meant an answer
    /// could be given and then quietly ignored — the one thing the feature
    /// promises not to do.
    @MainActor
    static func guessedStretches(from gaps: GapKeeper) async -> [MapMatcher.Run] {
        gaps.decidedStretches()
    }

    /// Counting is one pass over the stored cells, which is cheap next to
    /// drawing them, and it keeps the figures honest without a second copy
    /// of the truth to keep in step.
    /// After you have answered some gaps, put what you said on the map.
    ///
    /// A redraw, not a rebuild. Your answers live beside the fixes and are
    /// never written into them, so there is nothing to re-read: the
    /// snapping is asked to take the stretches again and the figures are
    /// counted from the result.
    @MainActor
    private func reconsiderAfterAnswers() async {
        await routes.reload()
        // Not `reconsider`, which throws every matched walk away and does
        // the whole history again to show one added route. An answer is
        // laid over the walking rather than mixed into it, so all that has
        // to go is the cached picture — and then the snapping is asked for
        // a new one here and now. It used to be left to the four-second
        // loop that runs while recording, so with recording off nothing
        // happened at all: an answer was stored, counted for nothing on
        // screen, and appeared at the next launch.
        await engine.answersChanged()
        await snapInBackground()
        recount()
    }

    private func recount() {
        let geography = CityGeography.shared
        #if DEBUG
        if testMode.isOn {
            let built = ExploredSummary.buildWithProgress(from: testMode.store.context,
                                                          geography: geography)
            summary = built.summary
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
        shownCells = ExploredSummary.cells(from: context)
    }

    @ViewBuilder
    private var content: some View {
        switch section {
        case .map where scenePhase == .background:
            // No map while the app is away.
            //
            // Clearing the overlays was not enough. MKMapView holds its
            // own tiles, its renderers and a good deal of Metal besides,
            // and none of that is given back while the view is still in
            // the hierarchy — measured at seventy megabytes that survived
            // every release the app does on the way out, and an app
            // holding seventy megabytes it is not drawing is the one iOS
            // closes first. Taking the view away gives it back. It is
            // rebuilt on return from the same state as any other
            // relaunch of the screen, which is where this screen already
            // comes from after the app has been in the background.
            Color.clear
        case .map:
            EnamelMapScreen(section: $section,
                            summary: summary,
                            routes: shownRoutes,
                            isRecording: recorder.isRunning,
                            health: recorder.health,
                            canFindMe: permissions.hasAnyLocation,
                            clearing: clearing,
                            snapped: snapped,
                            fogStrength: shownFogStrength,
                            showsRawTrack: shownRawTrack)
        case .boroughs:
            EnamelBoroughHost(section: $section,
                              progress: snapped.progress,
                              chosen: $chosenBorough,
                              here: here,
                              cells: shownCells,
                              routes: shownRoutes)
        case .you:
            EnamelYouScreen(section: $section,
                            summary: summary,
                            openSettings: { showingSettings = true },
                            progress: snapped.progress,
                            openBorough: { chosenBorough = $0; section = .boroughs },
                            openFixGaps: { showingFixGaps = true })
        }
    }

    /// The explored cells behind whichever dataset is on screen.
    @State private var shownCells: [H3Cell] = []
    /// A borough you picked yourself, which stands until you ask for the
    /// five again. Nil means "wherever I am".
    @State private var chosenBorough: String?
    @State private var here = CurrentBorough()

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
        let keeper = gapsNow

        #if DEBUG
        let context = testMode.isOn ? testMode.store.context : self.context
        let name = testMode.isOn ? "SnappedTest.bin" : "Snapped.bin"
        #else
        let context = self.context
        let name = "Snapped.bin"
        #endif

        let result = await engine.walking(
            for: runningFor, name: name,
            mark: { await Self.fingerprint(of: context) },
            fixes: { since in
                // Fetched on the main actor because that is where SwiftData
                // lives, but only bytes and values cross over, never a
                // SwiftData object, and the decoding happens in the engine.
                // A year of walking is fifty thousand fixes, and unpacking
                // those where the map is drawn is a visible stutter.
                let payloads = await Self.payloads(from: context, since: since)
                let unsaved = await Self.unsaved(from: recorder, since: since)
                return (payloads, unsaved)
            },
            activity: { from, to in
                await AppServices.shared.activity.spells(from: from, to: to)
            },
            steps: { from, to in
                await AppServices.shared.activity.steps(from: from, to: to)
            },
            guessed: {
                // Whichever history is on screen. A guess about a real walk
                // drawn over a generated one would be a picture of neither,
                // so the answers come from the same store the fixes do —
                // which is also what lets the whole path be tested, and
                // photographed, over generated walks.
                await Self.guessedStretches(from: keeper)
            })

        // If the data changed underneath — test mode switched on or off, a
        // preset rebuilt — this answer is about a store nobody is looking
        // at any more.
        if queue.accepts(dataset: runningFor, now: dataset), let result,
           scenePhase != .background {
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

    /// What the recorder is still holding, after a date. A read: nothing
    /// is written, so having the map open does not change the record.
    @MainActor
    private static func unsaved(from recorder: LocationRecorder, since: Date) -> [LocationSample] {
        recorder.unsaved.filter { $0.timestamp > since.timeIntervalSince1970 }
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
    /// Every metre of street the map shows as walked, so the guessed
    /// share is measured against all of it rather than against today.
    let walkedMetres: Double
    let close: () -> Void

    @State private var today = TodayStats()
    @State private var log: [EnamelSettingsScreen.Entry] = []
    @State private var showingTrack = false
    @State private var trackDaysBack = 0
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
                    RawTrackScreen(daysBack: $trackDaysBack)
                        .navigationTitle(trackDaysBack == 0
                                         ? "Today's raw track"
                                         : "Raw track, \(trackDaysBack) day"
                                           + (trackDaysBack == 1 ? "" : "s") + " ago")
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
            guessedGround: guessedGroundRow,
            testMode: testModeRow,
            todaysTrack: trackRow)
    }

    #if DEBUG
    /// Best → 10 m → 100 m, and 3 km last because the iOS 16.4 reports
    /// advise 100 m or better for staying alive: it is here to be tested,
    /// not to be chosen.
    /// Thirty minutes, ninety, three hours, and round again.
    private static func nextRest(after current: Double) -> Double {
        switch current {
        case ..<2_700: return 5_400
        case ..<9_000: return 10_800
        default: return 1_800
        }
    }

    private static func nextAccuracy(after current: LocationAccuracy) -> LocationAccuracy {
        switch current {
        case .best: return .metres(10)
        case .metres(let m) where m < 20: return .metres(100)
        case .metres(let m) where m < 200: return .metres(3000)
        default: return .best
        }
    }
    #endif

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
        case .moving: return recorder.health == .stalled ? "Recording, no signal" : "Recording"
        case .resting: return "Resting, still listening"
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

    /// Hands the pending gaps to the engine that holds the network, and
    /// stores what comes back.
    @MainActor
    static func decideTheGaps(all: Bool = false) async {
        let gaps = AppServices.shared.gaps
        let waiting = gaps.pending(all: all)
        guard !waiting.isEmpty else { return }
        // Off the main actor: it maps the street network and walks it.
        //
        // A detached task does not inherit cancellation, so leaving the app
        // used to leave this running — and it reads the whole street
        // network, which is exactly what going to the background is
        // supposed to give back. The handle is held and cancelled with the
        // task that started it.
        let work = Task.detached { SnapEngine.guesses(for: waiting) }
        let decided = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        guard !Task.isCancelled, !decided.isEmpty else { return }
        gaps.record(decided)
    }

    /// Draws the routes you already answered the right way round.
    ///
    /// Routes were stored as the streets in them, laid end to end in the
    /// direction each street happened to be surveyed in, so roughly half of
    /// them ran backwards and the line zigzagged. The answer — which
    /// streets you said you walked — was never in question and is not
    /// touched; only the line is written again, out of the route that was
    /// already stored. Once per launch, and nothing at all once the shapes
    /// are right, because a line that already matches is left alone.
    @MainActor
    static func relineYourAnswers(_ gaps: GapKeeper) async {
        let evidence = gaps.evidenceForRelining()
        guard !evidence.isEmpty else { return }
        let work = Task.detached {
            SnapEngine.relined(GapKeeper.answeredRoutes(from: evidence))
        }
        let lines = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        guard !Task.isCancelled, !lines.isEmpty else { return }
        gaps.keepRelined(lines)
    }

    /// How much of what you are looking at was never actually recorded.
    /// Anybody reading a map of their own life is owed this figure.
    private var guessedGroundRow: AnyView? {
        let gaps = AppServices.shared.gaps
        guard gaps.kept > 0 else { return nil }
        return AnyView(VStack(spacing: 0) {
            SettingsRowButton(name: "Guessed",
                              value: gaps.describedBriefly(
                                walkedMetres: walkedMetres)) {}
                .disabled(true)
            SettingsRowButton(name: "Work them out again", value: "rebuild") {
                Task { await Self.decideTheGaps(all: true) }
            }
        })
    }

    private var testModeRow: AnyView? {
        #if DEBUG
        guard testMode.isUnlocked else { return nil }
        return AnyView(VStack(spacing: 0) {
            SettingsRowButton(name: "Test mode", value: testMode.isOn ? "On" : "Off") {
                showingTestMode = true
            }
            // Real recording, real pavement, one accuracy at a time. The
            // only way to find out what each costs is to walk with it.
            SettingsRowButton(name: "Rest before GPS off",
                              value: String(format: "%.0f min",
                                            recorder.restBeforeSleeping / 60)) {
                recorder.useRestBeforeSleeping(
                    Self.nextRest(after: recorder.restBeforeSleeping))
            }
            SettingsRowButton(name: "Walking accuracy",
                              value: recorder.walkingAccuracy.describedBriefly) {
                recorder.useWalkingAccuracy(Self.nextAccuracy(after: recorder.walkingAccuracy))
            }
            SettingsRowButton(name: "Write a trial line", value: "now") {
                recorder.reportTrial("asked for")
            }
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

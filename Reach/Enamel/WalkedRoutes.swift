import Foundation
import Observation
import ReachCore
import SwiftData

/// The walked lines the map paints, kept up to date while you walk.
///
/// This only ever reads. It does not record, does not decide what a fix is
/// worth, and does not write anything back: the recorder owns all of that
/// and is untouched. What this does is turn the fixes already saved into
/// something drawable, and notice when there are new ones.
@Observable
@MainActor
final class WalkedRoutes {
    /// The overlay the map draws. Nil until the first load finishes —
    /// deliberately, because MapKit stops asking a renderer whose first
    /// draw produced nothing, so an empty overlay added early is an
    /// overlay that never appears.
    private(set) var overlay: SoftOverlay?
    private(set) var isLoading = true
    /// Bumped whenever the lines change, so the map knows to redraw.
    private(set) var revision = 0

    @ObservationIgnored private let container: ModelContainer?
    @ObservationIgnored private let store: RecordingStore?
    /// The timestamp of the last fix already drawn.
    @ObservationIgnored private var drawnThrough: TimeInterval = 0
    @ObservationIgnored private var watching: Task<Void, Never>?

    /// How often the store is asked for new fixes while the map is open.
    /// Walking a street you have walked before reaches no new hexagon, so
    /// waiting on the coverage count would leave the line short; and the
    /// recorder is not going to be changed to announce fixes.
    private static let pollInterval: Duration = .seconds(3)

    init(container: ModelContainer, store: RecordingStore) {
        self.container = container
        self.store = store
    }

    /// Lines handed over ready-made, for the design preview and for the
    /// replay it runs. Nothing is loaded and nothing is watched.
    init(showing overlay: SoftOverlay) {
        container = nil
        store = nil
        self.overlay = overlay
        isLoading = false
    }

    /// Swaps in a different set of lines, for the preview's replay.
    func show(_ overlay: SoftOverlay) {
        self.overlay = overlay
        isLoading = false
        revision += 1
    }

    // MARK: The first load

    /// Reads a year of walking without holding up the first frame.
    ///
    /// The decode is the expensive part — a year is hundreds of thousands
    /// of packed fixes — so it happens on its own context off the main
    /// actor, and only the finished lines come back. The map is on screen
    /// and usable throughout; the ribbon arrives when it is ready.
    func load() async {
        guard let container else { return }
        let loaded = await Task.detached(priority: .userInitiated) { () -> ([RouteLine], TimeInterval) in
            let context = ModelContext(container)
            let batches = (try? context.fetch(
                FetchDescriptor<PointBatch>(sortBy: [SortDescriptor(\.start)]))) ?? []
            // Every fix in time order first, then split into outings once.
            // Splitting batch by batch would put a break at every storage
            // seam, drawing a gap across a street that was walked straight
            // through.
            let samples = RouteBuilder.samples(from: batches)
            let lines = RouteBuilder.outings(from: samples).flatMap { RouteBuilder.lines(from: $0) }
            return (lines, samples.last?.timestamp ?? 0)
        }.value

        drawnThrough = loaded.1
        // Guessed routes are drawn with the walked ones, because a filled
        // gap is meant to look like ordinary walking rather than like a
        // repair. They arrive from a separate store and were never fixes,
        // so nothing they cover is counted.
        var lines = loaded.0
        let guessed = AppServices.shared.gaps.linesToDraw()
        for shape in guessed.filled {
            if let line = RouteBuilder.line(through: shape) { lines.append(line) }
        }
        overlay = SoftOverlay(lines: lines)
        isLoading = false
        revision += 1
    }

    /// Throws away what was loaded and loads again. Test mode replaces its
    /// whole store when a preset is built, a path is drawn or the data is
    /// cleared, so the lines read from the old one are no longer what is
    /// in it.
    func reload() async {
        guard container != nil else { return }
        drawnThrough = 0
        isLoading = true
        overlay = nil
        await load()
    }

    // MARK: Keeping up

    /// Starts watching for new fixes. Safe to call again; the second call
    /// does nothing.
    func watch() {
        guard watching == nil, store != nil else { return }
        watching = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollInterval)
                guard let self else { return }
                self.catchUp()
            }
        }
    }

    /// Stops watching. The map calls this when it goes off screen, so
    /// nothing is polled behind a screen nobody is looking at.
    func rest() {
        watching?.cancel()
        watching = nil
    }

    /// Adds whatever has been recorded since the last look.
    ///
    /// `samples(since:)` includes the fixes still waiting to be written, so
    /// a walk appears as it happens rather than when a batch happens to be
    /// saved.
    func catchUp() {
        guard let overlay, let store, !isLoading else { return }
        // Looked up from a little before the last drawn fix so the new
        // line can be joined to the old one, but only the part after it is
        // drawn: re-adding the last two minutes on every poll would pile
        // up a copy of the walk every three seconds.
        let window = Date(timeIntervalSince1970: max(0, drawnThrough - 120))
        let recent = store.samples(since: window)
        guard let first = recent.firstIndex(where: { $0.timestamp > drawnThrough }) else { return }
        // One fix before the new ones, as the anchor the line starts from.
        let fresh = Array(recent[max(0, first - 1)...])
        guard fresh.count >= 2, let newest = fresh.last?.timestamp else { return }

        let lines = RouteBuilder.outings(from: fresh).flatMap { RouteBuilder.lines(from: $0) }
        guard !lines.isEmpty else {
            // Nothing drawable in them, but they have been looked at.
            drawnThrough = newest
            return
        }
        drawnThrough = newest

        // A new user's overlay is empty, and MapKit stops asking a
        // renderer whose first draw produced nothing — so the first walk
        // would never appear without relaunching. Handing the map a new
        // overlay object makes it drop the old renderer and build one
        // whose first draw has the walk in it. Only ever on the first
        // lines; after that the overlay is added to in place.
        if overlay.isEmpty {
            self.overlay = SoftOverlay(lines: lines)
        } else {
            overlay.add(lines, over: 0)
        }
        revision += 1
    }
}

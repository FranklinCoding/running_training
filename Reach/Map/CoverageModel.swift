import Observation
import ReachCore
import UIKit

/// Explored cells for the map, kept in step with `RecordingStore`.
@Observable
@MainActor
final class CoverageModel {
    private(set) var cellCount = 0
    /// Bumped whenever cells are added, so the map knows to redraw.
    private(set) var revision = 0
    let overlay = HexOverlay()

    private let read: () -> [H3Cell]
    private(set) var isLoaded = false

    /// Built without reading anything.
    ///
    /// A year of walking is tens of thousands of hexagons, and loading
    /// them used to happen in `AppServices.init` — which runs on every
    /// launch, including the ones iOS makes in the background for a
    /// location event, where there is no map and never will be. That is
    /// the launch that has to cost nothing: it exists to write a fix down
    /// and go back to sleep.
    init(read: @escaping () -> [H3Cell]) {
        self.read = read
    }

    /// Cells that are already in hand: the previews and test mode, which
    /// build their own and have nothing to read from.
    convenience init(cells: [H3Cell]) {
        self.init(read: { cells })
        ready()
    }

    /// Reads the stored hexagons, once, when something is going to draw.
    func ready() {
        guard !isLoaded else { return }
        isLoaded = true
        let cells = read()
        overlay.add(cells)
        cellCount = cells.count
        revision += 1
    }

    /// New ground paints itself in along the path you walked: cells arrive
    /// in the order they were reached, and each starts a moment after the
    /// one before. Reduce Motion turns the stagger off and they simply
    /// appear.
    ///
    /// The whole run is capped, so arriving home with a thousand new cells
    /// after a day in the woods does not take a minute to draw.
    func add(_ cells: [H3Cell]) {
        guard !cells.isEmpty else { return }
        // Before the map has loaded there is nothing to paint on to, and
        // the store already holds these: they arrive with everything else
        // the first time `ready()` runs. Counting them here as well would
        // count them twice.
        guard isLoaded else {
            revision += 1
            return
        }
        let stagger: TimeInterval = UIAccessibility.isReduceMotionEnabled
            ? 0
            : min(0.05, 1.5 / Double(cells.count))
        overlay.add(cells, stagger: stagger)
        cellCount += cells.count
        revision += 1
    }

    var exploredSquareKilometres: Double {
        Double(cellCount) * H3.averageArea() / 1_000_000
    }
}

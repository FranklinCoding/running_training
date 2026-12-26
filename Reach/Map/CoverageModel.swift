import Observation
import ReachCore
import UIKit

/// Explored cells for the map, kept in step with `RecordingStore`.
@Observable
@MainActor
final class CoverageModel {
    private(set) var cellCount: Int
    /// Bumped whenever cells are added, so the map knows to redraw.
    private(set) var revision = 0
    let overlay = HexOverlay()

    init(cells: [H3Cell]) {
        overlay.add(cells)
        cellCount = cells.count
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

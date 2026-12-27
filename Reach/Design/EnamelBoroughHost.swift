#if DEBUG
import ReachCore
import SwiftUI

private let palette = Palette.enamel

/// Which borough the page is on.
///
/// It opens on the one you are standing in, worked out on the phone from the
/// hexagon under your feet. Outside New York, or before location is known,
/// it opens on all five and lets you pick — it never guesses, and it never
/// falls back to Manhattan just because Manhattan is first in the list.
struct EnamelBoroughHost: View {
    @Binding var section: EnamelSection
    let progress: ExploredProgress?
    /// Set once you pick one yourself, which overrides where you are
    /// standing until you ask for the five again.
    @Binding var chosen: String?
    let here: CurrentBorough
    let cells: [H3Cell]
    let routes: WalkedRoutes

    var body: some View {
        ZStack {
            palette.canvas.ignoresSafeArea()
            content
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                EnamelRail(section: $section)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background {
                LinearGradient(colors: [palette.canvas.opacity(0), palette.canvas],
                               startPoint: .top, endPoint: .center)
                    .ignoresSafeArea()
            }
        }
        .task { here.resolve() }
    }

    @ViewBuilder
    private var content: some View {
        if let progress {
            if let id = showing, let borough = progress.borough(id) {
                EnamelBoroughScreen(progress: borough,
                                    cells: cellsIn(borough),
                                    lines: linesIn(borough),
                                    outlines: outlines(for: borough),
                                    chooseAgain: { chosen = nil; askedForAll = true })
            } else {
                EnamelBoroughChooser(boroughs: progress.boroughs,
                                     reason: here.place == .locating || here.place == .unknown
                                         ? .locationUnavailable : .outsideTheCity) { id in
                    chosen = id
                    askedForAll = false
                }
            }
        } else {
            // The bundled geography could not be read. Rather than show
            // made-up percentages, say so.
            VStack(spacing: 8) {
                Text("The city's boundaries are missing from this build.")
                    .font(ReachFont.body(16))
                    .foregroundStyle(palette.ink)
                    .multilineTextAlignment(.center)
                Text("Your map and your walking are safe.")
                    .font(ReachFont.body(14))
                    .foregroundStyle(palette.inkDim)
            }
            .padding(40)
        }
    }

    /// Asked for the five explicitly, so standing in Brooklyn does not snap
    /// straight back to Brooklyn.
    @State private var askedForAll = false

    private var showing: String? {
        if let chosen { return chosen }
        if askedForAll { return nil }
        if case .inside(let id) = here.place { return id }
        return nil
    }

    // MARK: - What to draw the borough with

    private func cellsIn(_ borough: ExploredProgress.BoroughProgress) -> [H3Cell] {
        guard let geography = CityGeography.shared else { return [] }
        return cells.filter { geography.area(of: $0)?.boroughCode == borough.borough.code }
    }

    /// The walking inside this borough. Lines are kept whole: a walk that
    /// crosses a borough line is one walk, and cutting it at the line would
    /// draw a route that stops in the middle of a bridge.
    private func linesIn(_ borough: ExploredProgress.BoroughProgress) -> [RouteLine] {
        guard let overlay = routes.overlay, let geography = CityGeography.shared else { return [] }
        return overlay.allLines.filter { line in
            guard let first = line.points.first else { return false }
            let middle = line.points[line.points.count / 2].coordinate
            for point in [first.coordinate, middle] {
                guard let cell = H3.cell(at: GeoCoordinate(latitude: point.latitude,
                                                           longitude: point.longitude)) else { continue }
                if geography.area(of: cell)?.boroughCode == borough.borough.code { return true }
            }
            return false
        }
    }

    private func outlines(for borough: ExploredProgress.BoroughProgress) -> [[GeoCoordinate]] {
        guard let geography = CityGeography.shared else { return [] }
        return geography.areas
            .filter { $0.boroughCode == borough.borough.code }
            .flatMap(\.rings)
    }
}
#endif

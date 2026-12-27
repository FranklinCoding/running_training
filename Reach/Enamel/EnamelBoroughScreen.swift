// The borough page and the chooser.
//
// Every boundary on them comes from the city's own 2020 Neighborhood
// Tabulation Areas, clipped to the shoreline, and every number from the
// ground the map actually opens, divided by the ground there is to open
// in that place. So the page and the map are the same measurement twice,
// and walking every street in a neighbourhood finishes it.
import ReachCore
import SwiftUI

private let palette = Palette.enamel
private let direction = DesignDirection.enamel

// MARK: Borough

/// The explored cells of one borough, drawn as enamel tiles on the page: the
/// same material as the map, with no map under it. One picture, so the page
/// leads with a shape rather than with a stack of cards.
///
/// `outline` is the borough's own silhouette, every one of its areas drawn
/// as the city draws them. The walking sits inside the real shape, so an
/// early walk reads as a mark on a borough rather than as a shape floating
/// on its own.
struct ExploredShape: View {
    let cells: [H3Cell]
    /// The walked route. Drawn the same way as the map, so the page and
    /// the map agree about what explored ground looks like.
    var lines: [RouteLine] = []
    /// The rings to draw the borough with: one per area, in the city's own
    /// boundaries.
    var outlines: [[GeoCoordinate]] = []
    /// Sign green on the page. Night needs a brighter mix: the deep green
    /// of a real sign disappears into a dark background.
    var tile: Color = Color(light: 0x0E4A38, dark: 0x2E8E6B)
    var ghost: Color = palette.hairline

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            let shape = outlines.flatMap { $0 }
            // Every eighth fix is plenty to find the edges of the walking,
            // and fifty thousand conversions is not.
            let routePoints = lines.flatMap { line in
                stride(from: 0, to: line.points.count, by: 8).map { index -> GeoCoordinate in
                    let coordinate = line.points[index].coordinate
                    return GeoCoordinate(latitude: coordinate.latitude,
                                         longitude: coordinate.longitude)
                }
            }
            let all = shape + (routePoints.isEmpty
                               ? cells.compactMap { H3.center(of: $0) }
                               : routePoints)
            guard all.count > 1 else { return }

            let latitudes = all.map(\.latitude)
            let longitudes = all.map(\.longitude)
            // Worked out once. Asking for the smallest of six thousand
            // numbers inside the placing function, which runs tens of
            // thousands of times, is enough on its own to stop the page
            // ever appearing.
            let westEdge = longitudes.min()!, eastEdge = longitudes.max()!
            let southEdge = latitudes.min()!, northEdge = latitudes.max()!
            let midLatitude = (southEdge + northEdge) / 2
            let perDegreeLatitude = 111_320.0
            let perDegreeLongitude = perDegreeLatitude * cos(midLatitude * .pi / 180)
            let widthMetres = max(1, (eastEdge - westEdge) * perDegreeLongitude)
            let heightMetres = max(1, (northEdge - southEdge) * perDegreeLatitude)
            let inset: CGFloat = 14
            let scale = min((size.width - inset * 2) / widthMetres,
                            (size.height - inset * 2) / heightMetres)
            let originX = (size.width - widthMetres * scale) / 2
            let originY = (size.height - heightMetres * scale) / 2

            func place(_ point: GeoCoordinate) -> CGPoint {
                CGPoint(x: originX + (point.longitude - westEdge) * perDegreeLongitude * scale,
                        y: originY + (northEdge - point.latitude) * perDegreeLatitude * scale)
            }

            // The borough itself, every one of its areas filled with the
            // same colour and no stroke between them. They share their
            // edges exactly, so what appears is the one silhouette the
            // city would draw — without having to dissolve the boundaries
            // to get it.
            if !outlines.isEmpty {
                var border = Path()
                for ring in outlines where ring.count >= 3 {
                    border.addLines(ring.map(place))
                    border.closeSubpath()
                }
                context.fill(border, with: .color(ghost.opacity(0.55)))
            }

            // The same shape the map draws, by the same rule: a ribbon
            // along the streets. No honeycomb.
            do {

                // Round marks along the route, one per point of the page,
                // filled a few hundred at a time. Stroking the whole
                // year's walking as one path is work Core Graphics will
                // not finish, and the page would never appear.
                let radius = max(0.9, 12 * scale)
                let spacing = max(0.8, radius)
                var placed = Set<Int32>()
                var batch = Path()
                var inBatch = 0
                func mark(_ point: CGPoint) {
                    let key = Int32(point.x / spacing) &* 7919 &+ Int32(point.y / spacing)
                    guard placed.insert(key).inserted else { return }
                    batch.addEllipse(in: CGRect(x: point.x - radius, y: point.y - radius,
                                                width: radius * 2, height: radius * 2))
                    inBatch += 1
                    if inBatch >= 256 {
                        context.fill(batch, with: .color(tile))
                        batch = Path()
                        inBatch = 0
                    }
                }
                let metresPerPoint = 1 / max(scale, .leastNonzeroMagnitude)
                for line in lines {
                    var previous: CGPoint?
                    for point in line.points {
                        let coordinate = point.coordinate
                        let here = place(GeoCoordinate(latitude: coordinate.latitude,
                                                       longitude: coordinate.longitude))
                        defer { previous = here }
                        guard let last = previous else {
                            mark(here)
                            continue
                        }
                        // Along the leg too: fixes can be fifty metres
                        // apart, and the band must not come out dotted.
                        let dx = here.x - last.x, dy = here.y - last.y
                        let length = (dx * dx + dy * dy).squareRoot()
                        guard length * metresPerPoint < 500 else { continue }
                        let steps = min(40, max(1, Int((length / spacing).rounded(.up))))
                        for step in 1...steps {
                            let t = CGFloat(step) / CGFloat(steps)
                            mark(CGPoint(x: last.x + dx * t, y: last.y + dy * t))
                        }
                    }
                }
                if inBatch > 0 { context.fill(batch, with: .color(tile)) }
            }
        }
        .accessibilityHidden(true)
    }
}

struct EnamelBoroughScreen: View {
    let progress: MapProgress.Borough
    let cells: [H3Cell]
    var lines: [RouteLine] = []
    /// The borough's own shape, area by area.
    var outlines: [[GeoCoordinate]] = []
    /// Tapping the borough plate goes back to the five.
    var chooseAgain: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var hexColumn: CGFloat = 64
    @ScaledMetric(relativeTo: .body) private var percentColumn: CGFloat = 62

    private var hasWalked: Bool { progress.openedSquareMetres > 0 }

    /// "1.2 of 14.6 mi²" — what is open here against what there is to
    /// open. Both sides are the ground the map draws, so the sentence and
    /// the picture above it are the same fact twice.
    private var openedOfOpenable: String {
        let opened = Figures.area(squareMetres: progress.openedSquareMetres)
        let openable = Figures.area(squareMetres: progress.openableSquareMetres)
        return "\(opened.value) of \(openable.value) \(openable.symbol)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                figure
                headline
                table
            }
            .padding(.bottom, 20)
        }
        .background(palette.canvas)
        .safeAreaInset(edge: .bottom) { next }
    }

    // MARK: The picture

    private var figure: some View {
        ZStack(alignment: .bottomLeading) {
            if hasWalked {
                ExploredShape(cells: cells, lines: lines, outlines: outlines)
                    .frame(height: 250)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
            } else {
                // Not an empty box: a sentence.
                VStack(alignment: .leading, spacing: 6) {
                    Text("Nothing painted here yet.")
                        .font(ReachFont.display(direction, size: 24, relativeTo: .title2))
                        .foregroundStyle(palette.ink)
                    Text("One walk opens a few streets. That is enough to see from here.")
                        .font(ReachFont.body(15))
                        .foregroundStyle(palette.inkDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 20)
                .padding(.top, 44)
                .frame(height: 186, alignment: .topLeading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            // The one plate on the page, posted on the picture. It is also
            // the way back to the other four.
            boroughPlate
        }
    }

    @ViewBuilder
    private var boroughPlate: some View {
        if let chooseAgain {
            Button(action: chooseAgain) { plateFace }
                .buttonStyle(SignPress())
                .accessibilityLabel("\(progress.name). Change borough")
        } else {
            plateFace.accessibilityLabel(progress.name)
        }
    }

    private var plateFace: some View {
        Group {
            EnamelPlate(corner: 8) {
                HStack(spacing: 10) {
                    Text(progress.name.uppercased())
                        .font(ReachFont.display(direction, size: 26, relativeTo: .title2))
                        .foregroundStyle(palette.inkOnSurface)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(progress.borough.abbreviation)
                        .font(ReachFont.label(direction, size: 12))
                        .tracking(1)
                        .foregroundStyle(palette.inkOnSurface)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .overlay(Rectangle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
            }
            .fixedSize()
            .padding(.leading, 16)
            .padding(.bottom, -14)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: The number

    private var headline: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hasWalked {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(Figures.percent(progress.fraction))
                        .font(ReachFont.display(direction, size: 72))
                        .foregroundStyle(palette.signature)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .heroNumeral()
                        .layoutPriority(1)
                    Text("%")
                        .font(ReachFont.display(direction, size: 26, relativeTo: .title))
                        .foregroundStyle(palette.signature.opacity(0.75))
                    if !typeSize.isAccessibilitySize {
                        Spacer(minLength: 8)
                        thisWeek
                    }
                }
                Text("of \(progress.name) walked · \(openedOfOpenable) of streets opened")
                    .font(ReachFont.body(14))
                    .foregroundStyle(palette.inkDim)
                    .padding(.top, 2)
                lastWalk
                // At the largest text sizes the strip gets a line of its own
                // rather than fighting the number for the same one.
                if typeSize.isAccessibilitySize {
                    thisWeek.padding(.top, 12)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, hasWalked ? 34 : 30)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(hasWalked
                            ? "\(Figures.percent(progress.fraction)) percent of \(progress.name) walked, \(openedOfOpenable) of its streets opened"
                            : "Nothing walked in \(progress.name) yet")
    }

    /// What the last walk added. A kilometre of street is a few hundredths
    /// of a percent, which is invisible in the big number — so the page
    /// says it outright, in ground opened, where it is a number worth
    /// having.
    @ViewBuilder
    private var lastWalk: some View {
        if progress.openedOnLastWalk > 0 {
            Text("Your last walk here opened \(Figures.ground(squareMetres: progress.openedOnLastWalk)).")
                .font(ReachFont.body(14))
                .foregroundStyle(palette.ink)
                .padding(.top, 6)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Yellow means new, and only new, so this is a painted strip rather
    /// than yellow lettering.
    @ViewBuilder
    private var thisWeek: some View {
        if progress.openedThisWeek > 0 {
            Text("+\(Figures.ground(squareMetres: progress.openedThisWeek, uppercased: true)) THIS WEEK")
                .font(ReachFont.label(direction, size: 11))
                .tracking(1.2)
                .foregroundStyle(Color(hex: 0x14201C))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(palette.support)
        }
    }

    // MARK: The list

    private var table: some View {
        VStack(spacing: 0) {
            HStack {
                Text("NEIGHBORHOOD")
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Spacer(minLength: 8)
                if !typeSize.isAccessibilitySize {
                    Text(Figures.areaSymbol).frame(width: hexColumn, alignment: .trailing)
                }
                Text("%").frame(width: percentColumn, alignment: .trailing)
            }
            .font(ReachFont.label(direction, size: 10))
            .tracking(1.4)
            .foregroundStyle(palette.inkDim)
            .padding(.bottom, 7)
            .accessibilityHidden(true)

            Rectangle().fill(palette.ink.opacity(0.75)).frame(height: 1.5)

            ForEach(progress.neighborhoods) { area in
                row(area)
                Rectangle().fill(palette.hairline).frame(height: 0.5)
            }

            // Parks have their own list. They count towards the borough —
            // walking Prospect Park is exploring Brooklyn — but a park
            // ranked among neighbourhoods reads as a neighbourhood, and
            // "0% of Marine Park" is not the same kind of fact as "0% of
            // Sheepshead Bay".
            if !progress.parks.isEmpty {
                HStack {
                    Text("PARKS")
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Spacer(minLength: 8)
                    if !typeSize.isAccessibilitySize {
                        Text(Figures.areaSymbol).frame(width: hexColumn, alignment: .trailing)
                    }
                    Text("%").frame(width: percentColumn, alignment: .trailing)
                }
                .font(ReachFont.label(direction, size: 10))
                .tracking(1.4)
                .foregroundStyle(palette.inkDim)
                .padding(.top, 30)
                .padding(.bottom, 7)
                .accessibilityHidden(true)

                Rectangle().fill(palette.ink.opacity(0.75)).frame(height: 1.5)

                ForEach(progress.parks) { park in
                    row(park)
                    Rectangle().fill(palette.hairline).frame(height: 0.5)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 26)
    }

    /// Numbers right-aligned on a column rule, in tabular figures, so nothing
    /// shifts as they change.
    private func row(_ area: MapProgress.Place) -> some View {
        let walked = area.openedSquareMetres > 0
        return HStack(spacing: 8) {
            Text(area.name)
                .font(ReachFont.body(16))
                .foregroundStyle(walked ? palette.ink : palette.inkDim)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Spacer(minLength: 8)
            if !typeSize.isAccessibilitySize {
                Text(walked ? Figures.area(squareMetres: area.openedSquareMetres).value : "—")
                    .font(ReachFont.display(direction, size: 16, bold: false, relativeTo: .body))
                    .foregroundStyle(walked ? palette.ink : palette.inkDim)
                    .frame(width: hexColumn, alignment: .trailing)
            }
            Text(walked ? "\(Figures.percent(area.fraction))%" : "not yet")
                .font(walked ? ReachFont.display(direction, size: 16, relativeTo: .body)
                             : ReachFont.body(13))
                .foregroundStyle(walked ? palette.signature : palette.inkDim)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: percentColumn, alignment: .trailing)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(walked
                            ? "\(area.name), \(Figures.percent(area.fraction)) percent, "
                              + "\(Figures.area(squareMetres: area.openedSquareMetres).value) "
                              + "\(Figures.area(squareMetres: area.openedSquareMetres).symbol)"
                            : "\(area.name), not walked yet")
    }

    // MARK: Where to go next

    @ViewBuilder
    private var next: some View {
        if let nearest = progress.nearestUnvisited {
            EnamelPlate(fill: Color(hex: 0xF4F1E8), keyline: palette.surface.opacity(0.9), corner: 8) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(hasWalked ? "NEAREST BLANK" : "START ANYWHERE")
                            .font(ReachFont.label(direction, size: 10))
                            .tracking(1.6)
                            .foregroundStyle(palette.surface.opacity(0.7))
                        Text(nearest.name.uppercased())
                            .font(ReachFont.display(direction, size: 20, relativeTo: .title3))
                            .foregroundStyle(palette.surface)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    Spacer(minLength: 8)
                    if hasWalked, !typeSize.isAccessibilitySize {
                        Text(distanceLine(progress))
                            .font(ReachFont.label(direction, size: 11))
                            .tracking(1)
                            .foregroundStyle(palette.surface.opacity(0.8))
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 10)
            .background {
                palette.canvas
                    .overlay(alignment: .top) { Rectangle().fill(palette.hairline).frame(height: 0.5) }
                    .ignoresSafeArea()
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(hasWalked
                                ? "Nearest unwalked: \(nearest.name), \(distanceLine(progress, uppercased: false))"
                                : "Start anywhere: \(nearest.name)")
        }
    }
}


/// All five, when the phone cannot say which one you are in. No default,
/// and never Manhattan just because it comes first.
struct EnamelBoroughChooser: View {
    let boroughs: [MapProgress.Borough]
    let reason: Reason
    let choose: (String) -> Void

    enum Reason {
        case outsideTheCity
        case locationUnavailable

        var line: String {
            switch self {
            case .outsideTheCity: return "You're not in New York right now."
            case .locationUnavailable: return "Reach can't tell where you are."
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(reason.line)
                        .font(ReachFont.display(direction, size: 26, relativeTo: .title2))
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Pick a borough.")
                        .font(ReachFont.body(15))
                        .foregroundStyle(palette.inkDim)
                }
                .padding(.horizontal, 20)
                .padding(.top, 70)
                .padding(.bottom, 26)

                ForEach(boroughs) { borough in
                    Button { choose(borough.id) } label: {
                        EnamelPlate(corner: 8) {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(borough.name.uppercased())
                                    .font(ReachFont.display(direction, size: 22, relativeTo: .title3))
                                    .foregroundStyle(palette.inkOnSurface)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.6)
                                Spacer(minLength: 8)
                                Text(borough.openedSquareMetres > 0
                                     ? "\(Figures.percent(borough.fraction))%" : "—")
                                    .font(ReachFont.display(direction, size: 18, relativeTo: .body))
                                    .foregroundStyle(palette.inkOnSurfaceDim)
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 15)
                        }
                        .modifier(SinkOnPress())
                    }
                    .buttonStyle(SignPress())
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .accessibilityLabel(borough.openedSquareMetres > 0
                                        ? "\(borough.name), \(Figures.percent(borough.fraction)) percent walked"
                                        : "\(borough.name), not walked yet")
                }
            }
            .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.canvas)
    }
}

/// "1.9 MI NORTH-WEST", in the region's own units.
func distanceLine(_ progress: MapProgress.Borough, uppercased: Bool = true) -> String {
    guard let metres = progress.nearestUnvisitedDistance,
          let bearing = progress.nearestUnvisitedBearing else { return "" }
    let line = "\(Figures.distance(metres: metres)) \(ExploredProgress.compassPoint(bearing))"
    return uppercased ? line.uppercased() : line.lowercased()
}

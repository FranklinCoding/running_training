#if DEBUG
import ReachCore
import SwiftUI

// MARK: - Direction A: Enamel
//
// Idea: the streets you've walked, painted on a sign.
//
// New York labels itself in white-on-green enamel: Overpass is the open
// descendant of the Highway Gothic those plates were cut in. Explored ground
// is a solid painted plate with a keyline, so a screenshot reads as a sign
// even with the words removed. The one accent is bus-stop yellow, and it
// means one thing only: something new.

private let palette = Palette.enamel
private let direction = DesignDirection.enamel

/// Darkens a plate while it is held down, reading the state the button style
/// put in the environment.
private struct SinkOnPress: ViewModifier {
    @Environment(\.signIsPressed) private var pressed

    func body(content: Content) -> some View {
        content.overlay {
            Rectangle()
                .fill(.black.opacity(pressed ? 0.16 : 0))
                .allowsHitTesting(false)
        }
    }
}

/// How much of the bottom of the map the readout covers, so MapKit can move
/// its own logo and Legal link clear of it.
private struct BottomBarHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// A sign plate: painted field, keyline set in from the edge, standing a
/// little off the page the way a bolted sign stands off a wall.
struct EnamelPlate<Content: View>: View {
    var fill: Color = palette.surface
    var keyline: Color = .white.opacity(0.92)
    var corner: CGFloat = 8
    /// Set while the plate is being pressed: it sinks towards the page.
    var pressed: Bool = false
    @ViewBuilder var content: Content

    var body: some View {
        content
            .background(fill, in: RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: corner - 3, style: .continuous)
                    .inset(by: 5)
                    .strokeBorder(keyline, lineWidth: 1.5)
            }
            // Pressed, the top edge darkens and the shadow collapses, which
            // is what metal does when you push it into its fixing.
            .overlay {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(.black.opacity(pressed ? 0.14 : 0))
                    .blendMode(.plusDarker)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(pressed ? 0.10 : 0.22),
                    radius: pressed ? 1.5 : 5,
                    y: pressed ? 0.5 : 2.5)
            .scaleEffect(pressed ? 0.975 : 1)
            .animation(.spring(response: 0.18, dampingFraction: 0.62), value: pressed)
    }
}

/// Buttons made of sign plates: they go down on touch, not on release, with
/// a sharp little knock to match.
struct SignPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.signIsPressed, configuration.isPressed)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.18, dampingFraction: 0.62), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed { Haptics.play(.sign) }
            }
    }
}

private struct SignIsPressedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var signIsPressed: Bool {
        get { self[SignIsPressedKey.self] }
        set { self[SignIsPressedKey.self] = newValue }
    }
}

// MARK: Map

struct EnamelMapScreen: View {
    @Environment(\.colorScheme) private var scheme
    let data: DesignPreviewData
    let coverage: CoverageModel
    let isRecording: Bool
    /// Which explored layer is on trial. Hexagons still do the counting.
    var style: MapStyle = .veil
    /// Built once by the host. Rebuilding it per update would take the
    /// layer off the map and put it back on between every pair of frames,
    /// and each freshly drawn tile would be thrown away with it.
    let overlay: SoftOverlay
    var zoom: DesignMapView.Zoom = .neighborhood
    @State private var section = PreviewSection.map
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var railWidth: CGFloat = 52
    @ScaledMetric(relativeTo: .caption) private var railHeight: CGFloat = 46
    @State private var barHeight: CGFloat = 0

    var body: some View {
        SoftMapView(overlay: overlay,
                    revision: coverage.revision,
                    style: style,
                    paint: scheme == .dark ? .night : .day,
                    dark: scheme == .dark,
                    region: zoom.region,
                    // Pushes Apple's logo and Legal link up above the
                    // readout instead of letting the sign cover them.
                    bottomInset: barHeight)
            .ignoresSafeArea()
            .overlay(alignment: .topLeading) { lamp.padding(.horizontal, 16).padding(.top, 8) }
            .overlay(alignment: .bottom) {
                // Side by side normally. At accessibility sizes neither fits
                // beside the other, so the rail lies down above the readout.
                Group {
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 10) {
                            rail
                            readout
                        }
                    } else {
                        HStack(alignment: .bottom, spacing: 12) {
                            readout.layoutPriority(1)
                            Spacer(minLength: 0)
                            rail
                        }
                    }
                }
                .padding(16)
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(key: BottomBarHeight.self, value: geometry.size.height)
                    }
                }
            }
            .onPreferenceChange(BottomBarHeight.self) { barHeight = $0 }
    }

    private var lamp: some View {
        EnamelPlate {
            HStack(spacing: 8) {
                // A lit bulb, not a yellow light: yellow is reserved for
                // something new. Hollow when it is off, so the state does
                // not depend on colour.
                Circle()
                    .fill(isRecording ? Color.white : Color.clear)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().strokeBorder(.white.opacity(isRecording ? 0.9 : 0.55), lineWidth: 1.5))
                    .shadow(color: isRecording ? Color.white.opacity(0.8) : .clear, radius: 5)
                Text(isRecording ? "RECORDING" : "STOPPED")
                    .font(ReachFont.label(direction, size: 11))
                    .tracking(1.4)
                    .foregroundStyle(palette.inkOnSurface)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isRecording ? "Recording" : "Not recording")
    }

    @ViewBuilder
    private var readout: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let latest = data.latest, data.totalCells > 0 {
                EnamelPlate(fill: palette.support, keyline: palette.surface.opacity(0.85), corner: 6) {
                    Text("NEW · \(latest.hexagons) IN \(latest.neighborhood.uppercased())")
                        .font(ReachFont.label(direction, size: 12))
                        .tracking(1.3)
                        .foregroundStyle(Color(hex: 0x14201C))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                }
                .accessibilityLabel("\(latest.hexagons) new hexagons in \(latest.neighborhood), \(latest.when())")
            }

            EnamelPlate {
                if data.totalCells == 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("NOTHING PAINTED YET")
                            .font(ReachFont.label(direction, size: 12))
                            .tracking(1.6)
                            .foregroundStyle(palette.inkOnSurfaceDim)
                        Text("Walk out the door.\nThe map fills in behind you.")
                            .font(ReachFont.body(17))
                            .foregroundStyle(palette.inkOnSurface)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 18)
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("EXPLORED")
                            .font(ReachFont.label(direction, size: 12))
                            .tracking(1.8)
                            .foregroundStyle(palette.inkOnSurfaceDim)
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(Figures.area(squareMetres: data.squareMetres).value)
                                .font(ReachFont.display(direction, size: 62))
                                .foregroundStyle(palette.inkOnSurface)
                                .lineLimit(1)
                                .fixedSize()
                                .heroNumeral()
                            Text(Figures.area(squareMetres: data.squareMetres).symbol)
                                .font(ReachFont.display(direction, size: 22, relativeTo: .title2))
                                .foregroundStyle(palette.inkOnSurface.opacity(0.85))
                                .lineLimit(1)
                                .fixedSize()
                        }
                        // The city percentage is the first thing to go when
                        // the type gets big: the count carries the meaning.
                        Text(typeSize.isAccessibilitySize
                             ? "\(Figures.count(data.totalCells)) HEXAGONS"
                             : "\(Figures.count(data.totalCells)) HEXAGONS · \(Figures.percent(data.cityFraction))% OF THE CITY")
                            .font(ReachFont.label(direction, size: 11))
                            .tracking(1.1)
                            .foregroundStyle(palette.inkOnSurfaceDim)
                            .lineLimit(2)
                            .minimumScaleFactor(0.75)
                            .padding(.top, 4)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(Figures.area(squareMetres: data.squareMetres).value) square \(Units.system() == .imperial ? "miles" : "kilometres") explored, \(Figures.count(data.totalCells)) hexagons")
        }
    }

    /// Three plates bolted together, like a sign post. The direction's
    /// navigation: no system tab bar anywhere.
    private var rail: some View {
        let lying = typeSize.isAccessibilitySize
        let layout = lying ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return layout {
            ForEach(PreviewSection.allCases) { item in
                let active = item == section
                Button {
                    section = item
                } label: {
                    Text(item.shortName)
                        .font(ReachFont.label(direction, size: 11))
                        .tracking(1.1)
                        // Reverse-cut, the way a sign shop marks the one
                        // you are on. Yellow is not available for this.
                        .foregroundStyle(active ? palette.surface : palette.inkOnSurface)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, lying ? 14 : 0)
                        .frame(width: lying ? nil : railWidth, height: railHeight)
                        .background(active ? Color(hex: 0xF4F1E8) : palette.surface)
                        .modifier(SinkOnPress())
                }
                .buttonStyle(SignPress())
                .accessibilityLabel(item.name)
                if item != PreviewSection.allCases.last {
                    // Pinned across the join: a divider free to grow would
                    // stretch the rail and the keyline would miss the plates.
                    Rectangle().fill(.white.opacity(0.35))
                        .frame(width: lying ? 1 : railWidth, height: lying ? railHeight : 1)
                }
            }
        }
        .fixedSize()
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.white.opacity(0.9), lineWidth: 1.5)
        }
        .compactControl()
    }
}

// MARK: Borough

/// The explored cells of one borough, drawn as enamel tiles on the page: the
/// same material as the map, with no map under it. One picture, so the page
/// leads with a shape rather than with a stack of cards.
///
/// `outline` is the borough's own silhouette. Stage 3 fills it in from the
/// 2020 Neighborhood Tabulation Areas, and the tiles then sit inside the real
/// shape of the borough; until it arrives the tiles are fitted on their own.
struct ExploredShape: View {
    let cells: [H3Cell]
    /// The walked route, for the ribbon style.
    var lines: [RouteLine] = []
    /// Drawn the same way as the map, so the page and the map agree about
    /// what explored ground looks like.
    var style: MapStyle = .veil
    var outline: [GeoCoordinate]? = nil
    /// Sign green on the page. Night needs a brighter mix: the deep green
    /// of a real sign disappears into a dark background.
    var tile: Color = Color(light: 0x0E4A38, dark: 0x2E8E6B)
    var ghost: Color = palette.hairline

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            let shape = outline ?? []
            // Every eighth fix is plenty to find the edges of the walking,
            // and fifty thousand conversions is not.
            let routePoints = lines.flatMap { line in
                stride(from: 0, to: line.points.count, by: 8).map { index -> GeoCoordinate in
                    let coordinate = line.points[index].coordinate
                    return GeoCoordinate(latitude: coordinate.latitude,
                                         longitude: coordinate.longitude)
                }
            }
            let all = shape + (style == .ribbon && !routePoints.isEmpty
                               ? routePoints
                               : cells.compactMap { H3.center(of: $0) })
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

            if !shape.isEmpty {
                var border = Path()
                border.addLines(shape.map(place))
                border.closeSubpath()
                context.fill(border, with: .color(ghost.opacity(0.5)))
            }

            // The same shape the map draws, by the same rule: a soft blob
            // for the veil, a ribbon for the streets. No honeycomb.
            switch style {
            case .veil:
                // A little past the cell's outer radius, so neighbours
                // overlap instead of leaving diamonds of gap between them.
                // Never below a point, or a short walk would vanish here.
                let radius = max(1.1, 31 * scale)
                var blob = Path()
                for cell in cells {
                    guard let centre = H3.center(of: cell) else { continue }
                    let point = place(centre)
                    blob.addEllipse(in: CGRect(x: point.x - radius, y: point.y - radius,
                                               width: radius * 2, height: radius * 2))
                }
                context.fill(blob, with: .color(tile))
            case .ribbon:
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
    let progress: PreviewGeography.BoroughProgress
    let cells: [H3Cell]
    var lines: [RouteLine] = []
    var style: MapStyle = .veil
    /// Tapping the borough plate goes back to the five.
    var chooseAgain: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var hexColumn: CGFloat = 64
    @ScaledMetric(relativeTo: .body) private var percentColumn: CGFloat = 62

    private var hasWalked: Bool { progress.hexagons > 0 }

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
                ExploredShape(cells: cells, lines: lines, style: style)
                    .frame(height: 250)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
            } else {
                // Not an empty box: a sentence.
                VStack(alignment: .leading, spacing: 6) {
                    Text("Nothing painted here yet.")
                        .font(ReachFont.display(direction, size: 24, relativeTo: .title2))
                        .foregroundStyle(palette.ink)
                    Text("One walk is about 28 hexagons. That is enough to see from here.")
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
                Text("of \(progress.name) walked · \(Figures.count(progress.hexagons)) of \(Figures.count(progress.borough.hexagonTotal)) hexagons")
                    .font(ReachFont.body(14))
                    .foregroundStyle(palette.inkDim)
                    .padding(.top, 2)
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
                            ? "\(Figures.percent(progress.fraction)) percent of \(progress.name) walked, \(Figures.count(progress.hexagons)) of \(Figures.count(progress.borough.hexagonTotal)) hexagons"
                            : "No hexagons in \(progress.name) yet")
    }

    /// Yellow means new, and only new, so this is a painted strip rather
    /// than yellow lettering.
    @ViewBuilder
    private var thisWeek: some View {
        if progress.hexagonsThisWeek > 0 {
            Text("+\(Figures.count(progress.hexagonsThisWeek)) THIS WEEK")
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
                    Text("HEX").frame(width: hexColumn, alignment: .trailing)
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
        }
        .padding(.horizontal, 20)
        .padding(.top, 26)
    }

    /// Numbers right-aligned on a column rule, in tabular figures, so nothing
    /// shifts as they change.
    private func row(_ area: PreviewGeography.NeighborhoodProgress) -> some View {
        let walked = area.hexagons > 0
        return HStack(spacing: 8) {
            Text(area.name)
                .font(ReachFont.body(16))
                .foregroundStyle(walked ? palette.ink : palette.inkDim)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Spacer(minLength: 8)
            if !typeSize.isAccessibilitySize {
                Text(walked ? Figures.count(area.hexagons) : "—")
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
                            ? "\(area.name), \(Figures.percent(area.fraction)) percent, \(Figures.count(area.hexagons)) hexagons"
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
    let boroughs: [PreviewGeography.BoroughProgress]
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
                                Text(borough.hexagons > 0 ? "\(Figures.percent(borough.fraction))%" : "—")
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
                    .accessibilityLabel(borough.hexagons > 0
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
func distanceLine(_ progress: PreviewGeography.BoroughProgress, uppercased: Bool = true) -> String {
    guard let metres = progress.nearestUnvisitedDistance,
          let bearing = progress.nearestUnvisitedBearing else { return "" }
    let line = "\(Figures.distance(metres: metres)) \(PreviewGeography.compassPoint(bearing))"
    return uppercased ? line.uppercased() : line.lowercased()
}

/// The three places a direction has to get you to. Stage 3 and 4 fill the
/// last two in; for now the preview only draws Map and Boroughs.
enum PreviewSection: String, CaseIterable, Identifiable {
    case map, boroughs, you

    var id: String { rawValue }

    var name: String {
        switch self {
        case .map: return "Map"
        case .boroughs: return "Boroughs"
        case .you: return "You"
        }
    }

    var shortName: String {
        switch self {
        case .map: return "MAP"
        case .boroughs: return "BORO"
        case .you: return "YOU"
        }
    }
}
#endif

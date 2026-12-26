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
struct SinkOnPress: ViewModifier {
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
    /// Set when the map is showing one outing on its own, so the sign can
    /// quote that walk's own distance and hexagons instead of a lifetime
    /// total that has nothing to do with what is drawn.
    var oneWalk: DesignPreviewData.Walk?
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
            if let walk = oneWalk { oneWalkPlate(walk) } else { lifetimePlate }
        }
    }

    /// What is on the map is one outing, so this is what the sign says.
    private func oneWalkPlate(_ walk: DesignPreviewData.Walk) -> some View {
        EnamelPlate {
            VStack(alignment: .leading, spacing: 2) {
                Text("ONE WALK · \(walk.start.formatted(.dateTime.month(.abbreviated).day()))")
                    .font(ReachFont.label(direction, size: 12))
                    .tracking(1.8)
                    .foregroundStyle(palette.inkOnSurfaceDim)
                Text(Figures.distance(metres: walk.metres))
                    .font(ReachFont.display(direction, size: 62))
                    .foregroundStyle(palette.inkOnSurface)
                    .lineLimit(1)
                    .fixedSize()
                    .heroNumeral()
                Text("\(Figures.count(walk.cells.count)) HEXAGONS")
                    .font(ReachFont.label(direction, size: 11))
                    .tracking(1.1)
                    .foregroundStyle(palette.inkOnSurfaceDim)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("One walk, \(Figures.distance(metres: walk.metres)), \(walk.cells.count) hexagons")
    }

    @ViewBuilder
    private var lifetimePlate: some View {
        Group {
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
            ForEach(PreviewSection.railStops) { item in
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
                if item != PreviewSection.railStops.last {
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
    case map, boroughs, you, settings, onboarding

    var id: String { rawValue }

    var name: String {
        switch self {
        case .map: return "Map"
        case .boroughs: return "Boroughs"
        case .you: return "You"
        case .settings: return "Settings"
        case .onboarding: return "Onboarding"
        }
    }

    var shortName: String {
        switch self {
        case .map: return "MAP"
        case .boroughs: return "BORO"
        case .you: return "YOU"
        case .settings: return "SET"
        case .onboarding: return "INTRO"
        }
    }

    /// The three the rail carries. Settings lives behind You, and
    /// onboarding is only ever seen once.
    static let railStops: [PreviewSection] = [.map, .boroughs, .you]
}

// MARK: You

/// What you have done, all of it, and the one thing worth showing anyone
/// else.
///
/// The brief's rule for the shareable image is that it shows shapes and
/// totals, never streets, never home, never a recent route — so the card
/// is built from borough names and proportions and has no geometry in it
/// at all. Nothing here can give away where anybody lives.
struct EnamelYouScreen: View {
    let data: DesignPreviewData
    /// Opens Settings. The rail has three stops and Settings is not one of
    /// them: it belongs behind the page about you.
    var openSettings: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var valueColumn: CGFloat = 96
    @State private var cardImage: Image?

    private var hasWalked: Bool { data.totalCells > 0 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                card
                if hasWalked {
                    shareRow
                    table
                    streetNames
                }  else {
                    invitation
                }
                settingsPlate
            }
            .padding(.bottom, 28)
        }
        .background(palette.canvas)
        .task { cardImage = rendered() }
    }

    /// The card as a picture, drawn at three times its size so it holds up
    /// wherever it is sent.
    @MainActor
    private func rendered() -> Image? {
        let renderer = ImageRenderer(content:
            card
                .frame(width: 360)
                .environment(\.colorScheme, .light))
        renderer.scale = 3
        return renderer.uiImage.map { Image(uiImage: $0) }
    }

    // MARK: The card

    /// The thing you would show someone: one number, the five boroughs as
    /// bars, and nothing that says where you have been.
    private var card: some View {
        EnamelPlate(corner: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text("REACH · NEW YORK")
                    .font(ReachFont.label(direction, size: 11))
                    .tracking(2.0)
                    .foregroundStyle(palette.inkOnSurfaceDim)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Figures.area(squareMetres: data.squareMetres).value)
                        .font(ReachFont.display(direction, size: 66))
                        .foregroundStyle(palette.inkOnSurface)
                        .lineLimit(1)
                        .fixedSize()
                        .heroNumeral()
                    Text(Figures.area(squareMetres: data.squareMetres).symbol)
                        .font(ReachFont.display(direction, size: 22, relativeTo: .title2))
                        .foregroundStyle(palette.inkOnSurface.opacity(0.85))
                        .fixedSize()
                }
                .padding(.top, 2)
                Text("\(Figures.count(data.totalCells)) HEXAGONS WALKED")
                    .font(ReachFont.label(direction, size: 11))
                    .tracking(1.3)
                    .foregroundStyle(palette.inkOnSurfaceDim)
                    .padding(.bottom, 16)

                ForEach(PreviewGeography.boroughs, id: \.id) { borough in
                    bar(for: borough)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(Figures.area(squareMetres: data.squareMetres).value) square \(Units.system() == .imperial ? "miles" : "kilometres"), \(Figures.count(data.totalCells)) hexagons")
    }

    private func bar(for borough: PreviewGeography.Borough) -> some View {
        let walked = data.boroughs.first { $0.id == borough.id }
        let fraction = walked.map { $0.fraction } ?? 0
        return HStack(spacing: 10) {
            Text(borough.abbreviation)
                .font(ReachFont.label(direction, size: 11))
                .tracking(1.2)
                .foregroundStyle(palette.inkOnSurfaceDim)
                .frame(width: 26, alignment: .leading)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.inkOnSurface.opacity(0.16))
                    Capsule()
                        .fill(BoroughColor.color(for: borough.id))
                        // Never nothing: a borough you have been in shows a
                        // stub even at a hundredth of a percent, or a real
                        // walk would read as having not happened.
                        .frame(width: fraction > 0
                               ? max(5, geometry.size.width * min(1, fraction * 6))
                               : 0)
                }
            }
            .frame(height: 7)
            Text(walker(fraction))
                .font(ReachFont.label(direction, size: 11))
                .foregroundStyle(palette.inkOnSurfaceDim)
                .monospacedDigit()
                .frame(width: 54, alignment: .trailing)
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(borough.name), \(walker(fraction)) walked")
    }

    /// Two decimals below ten per cent: a mile of walking is hundredths of
    /// a borough, and rounding it to zero is a lie about a real walk.
    private func walker(_ fraction: Double) -> String {
        fraction <= 0 ? "—" : "\(Figures.percent(fraction))%"
    }

    @ViewBuilder
    private var shareRow: some View {
        // The picture handed over is this card and nothing else: totals and
        // bars, no geometry, so it cannot show a street, a route or where
        // anybody lives.
        if let cardImage {
            ShareLink(item: cardImage,
                      preview: SharePreview("Reach · New York", image: cardImage)) {
                EnamelPlate(fill: palette.support, keyline: palette.surface.opacity(0.85),
                            corner: 6) {
                    Text("SHARE THE CARD")
                        .font(ReachFont.label(direction, size: 12))
                        .tracking(1.6)
                        .foregroundStyle(Color(hex: 0x14201C))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                }
                .modifier(SinkOnPress())
            }
            .buttonStyle(SignPress())
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .accessibilityLabel("Share the card. Totals only, no streets")
        }
    }

    // MARK: All time

    private var table: some View {
        VStack(spacing: 0) {
            heading("ALL TIME")
            row("First walk", data.firstDay.map {
                $0.formatted(.dateTime.month(.abbreviated).day().year())
            } ?? "—", numeric: false)
            row("Days with new ground", Figures.count(data.daysWithNewGround))
            row("Best day", data.bestDay.map { Figures.count($0.hexagons) } ?? "—",
                note: data.bestDay.map { $0.date.formatted(.dateTime.month(.abbreviated).day()) })
            row("Boroughs stood in", "\(data.boroughsTouched) of 5")
            row("Of the whole city", "\(Figures.percent(data.cityFraction))%")
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
    }

    private func heading(_ text: String) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(text)
                    .font(ReachFont.label(direction, size: 10))
                    .tracking(1.4)
                    .foregroundStyle(palette.inkDim)
                Spacer()
            }
            .padding(.bottom, 7)
            Rectangle().fill(palette.ink.opacity(0.75)).frame(height: 1.5)
        }
    }

    private func row(_ name: String, _ value: String, note: String? = nil,
                     numeric: Bool = true) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(name)
                    .font(ReachFont.body(16))
                    .foregroundStyle(palette.ink)
                if let note, !typeSize.isAccessibilitySize {
                    Text(note)
                        .font(ReachFont.label(direction, size: 10))
                        .tracking(1.0)
                        .foregroundStyle(palette.inkDim)
                }
                Spacer(minLength: 8)
                Text(value)
                    .font(ReachFont.display(direction, size: 17, relativeTo: .body))
                    .foregroundStyle(palette.ink)
                    .monospacedDigit()
                    .lineLimit(1)
                    // Numbers line up in a column; a date is not a number
                    // and gets the room it needs rather than being wrapped
                    // across two lines to keep a column that is not there.
                    .frame(width: numeric && !typeSize.isAccessibilitySize ? valueColumn : nil,
                           alignment: .trailing)
            }
            .padding(.vertical, 11)
            Rectangle().fill(palette.hairline).frame(height: 0.5)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Street Names

    /// The collection, which Stage 4 fills in. Nothing is claimed as
    /// earned: these are the shapes the plates will take, with the hint
    /// each locked one shows and no invented counts.
    private var streetNames: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("STREET NAMES")
            Text("Titles you keep, worked out on this phone. They arrive with Stage 4.")
                .font(ReachFont.body(15))
                .foregroundStyle(palette.inkDim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            ForEach(Self.hints, id: \.self) { hint in
                HStack(spacing: 12) {
                    EnamelPlate(fill: palette.canvas, keyline: palette.hairline, corner: 5) {
                        Text("LOCKED")
                            .font(ReachFont.label(direction, size: 9))
                            .tracking(1.2)
                            .foregroundStyle(palette.inkDim)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                    }
                    Text(hint)
                        .font(ReachFont.body(15))
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 9)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Locked. \(hint)")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 26)
    }

    private static let hints = [
        "Keep going in one borough.",
        "Stand in all five.",
        "Walk the same street enough times that it knows you.",
        "Go out when the city is quiet.",
    ]

    // MARK: Empty, and the way to Settings

    private var invitation: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Nothing to show yet.")
                .font(ReachFont.display(direction, size: 26, relativeTo: .title2))
                .foregroundStyle(palette.ink)
            Text("Walk out the door. This page fills in behind you, and the card becomes worth showing someone.")
                .font(ReachFont.body(16))
                .foregroundStyle(palette.inkDim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.top, 26)
    }

    private var settingsPlate: some View {
        Button {
            openSettings?()
        } label: {
            EnamelPlate {
                HStack {
                    Text("SETTINGS")
                        .font(ReachFont.label(direction, size: 13))
                        .tracking(2.0)
                        .foregroundStyle(palette.inkOnSurface)
                    Spacer()
                    Text("RECORDING · PERMISSIONS · PRIVACY")
                        .font(ReachFont.label(direction, size: 9))
                        .tracking(1.0)
                        .foregroundStyle(palette.inkOnSurfaceDim)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }
            .modifier(SinkOnPress())
        }
        .buttonStyle(SignPress())
        .padding(.horizontal, 16)
        .padding(.top, 28)
        .accessibilityLabel("Settings. Recording, permissions and privacy")
    }
}

// MARK: Settings

/// Settings, with the Recording tab folded into it.
///
/// This is the one screen the brief lets be a list, because a list is what
/// settings are. What is painted is the frame around it: a sign at the top,
/// the direction's type, the direction's green on the switch. The
/// diagnostics stay exactly as they were, battery log and all, because
/// they are what the recorder gets debugged with.
struct EnamelSettingsScreen: View {
    @Binding var isRecording: Bool
    var locationState: String
    var motionState: String
    var needsPermission: Bool
    var fixesToday: Int
    var metresToday: Double
    var hexagons: Int
    var log: [EnamelSettingsScreen.Entry]
    var version: String
    var openPermissions: (() -> Void)?
    var close: (() -> Void)?

    struct Entry: Identifiable {
        let id: Int
        let kind: String
        let message: String
        let date: Date
        let battery: Double?
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                recordingPlate
                group("PERMISSIONS") {
                    line("Location", locationState)
                    line("Motion & Fitness", motionState)
                }
                if needsPermission { permissionButton }
                group("PRIVACY") {
                    Text("Everything stays on this iPhone. No account, no servers, no analytics, and the app makes no network calls of its own.")
                        .font(ReachFont.body(15))
                        .foregroundStyle(palette.inkDim)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 10)
                }
                group("TODAY") {
                    line("Fixes recorded", Figures.count(fixesToday))
                    line("Distance", Figures.distance(metres: metresToday))
                    line("Hexagons, all time", Figures.count(hexagons))
                }
                group("DIAGNOSTICS") {
                    if log.isEmpty {
                        Text("Nothing logged yet.")
                            .font(ReachFont.body(15))
                            .foregroundStyle(palette.inkDim)
                            .padding(.vertical, 10)
                    }
                    ForEach(log) { entry in
                        logRow(entry)
                    }
                }
                Text("Reach \(version)")
                    .font(ReachFont.label(direction, size: 10))
                    .tracking(1.2)
                    .foregroundStyle(palette.inkDim)
                    .padding(.horizontal, 20)
                    .padding(.top, 26)
            }
            .padding(.bottom, 30)
        }
        .background(palette.canvas)
    }

    private var header: some View {
        HStack {
            EnamelPlate {
                Text("SETTINGS")
                    .font(ReachFont.display(direction, size: 24, relativeTo: .title2))
                    .tracking(1.5)
                    .foregroundStyle(palette.inkOnSurface)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
            }
            Spacer(minLength: 0)
            if let close {
                Button(action: close) {
                    Text("DONE")
                        .font(ReachFont.label(direction, size: 12))
                        .tracking(1.6)
                        .foregroundStyle(palette.ink)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                }
                .accessibilityLabel("Close settings")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    /// The one control that matters, given its own sign.
    private var recordingPlate: some View {
        EnamelPlate {
            Toggle(isOn: $isRecording) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("RECORD WHERE I GO")
                        .font(ReachFont.label(direction, size: 12))
                        .tracking(1.5)
                        .foregroundStyle(palette.inkOnSurface)
                    Text(isRecording
                         ? "Running in the background. GPS goes off when you stand still."
                         : "Nothing is being recorded. Your map is kept.")
                        .font(ReachFont.body(13))
                        .foregroundStyle(palette.inkOnSurfaceDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(palette.live)
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
    }

    private var permissionButton: some View {
        Button { openPermissions?() } label: {
            EnamelPlate(fill: palette.support, keyline: palette.surface.opacity(0.85), corner: 6) {
                Text("OPEN IOS SETTINGS")
                    .font(ReachFont.label(direction, size: 12))
                    .tracking(1.6)
                    .foregroundStyle(Color(hex: 0x14201C))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
            }
            .modifier(SinkOnPress())
        }
        .buttonStyle(SignPress())
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    @ViewBuilder
    private func group<Content: View>(_ title: String,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .font(ReachFont.label(direction, size: 10))
                    .tracking(1.4)
                    .foregroundStyle(palette.inkDim)
                Spacer()
            }
            .padding(.bottom, 7)
            Rectangle().fill(palette.ink.opacity(0.75)).frame(height: 1.5)
            content()
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
    }

    private func line(_ name: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(name)
                    .font(ReachFont.body(16))
                    .foregroundStyle(palette.ink)
                Spacer(minLength: 8)
                Text(value)
                    .font(ReachFont.display(direction, size: 16, relativeTo: .body))
                    .foregroundStyle(palette.ink)
                    .monospacedDigit()
            }
            .padding(.vertical, 11)
            Rectangle().fill(palette.hairline).frame(height: 0.5)
        }
        .accessibilityElement(children: .combine)
    }

    private func logRow(_ entry: Entry) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.kind.uppercased())
                    .font(ReachFont.label(direction, size: 10))
                    .tracking(1.2)
                    .foregroundStyle(palette.ink)
                    .frame(width: 92, alignment: .leading)
                Text(entry.message)
                    .font(ReachFont.body(14))
                    .foregroundStyle(palette.inkDim)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(entry.date.formatted(.dateTime.hour().minute()))
                        .font(ReachFont.label(direction, size: 10))
                        .foregroundStyle(palette.inkDim)
                        .monospacedDigit()
                    if let battery = entry.battery {
                        Text("\(Int((battery * 100).rounded()))%")
                            .font(ReachFont.label(direction, size: 10))
                            .foregroundStyle(palette.inkDim)
                            .monospacedDigit()
                    }
                }
            }
            .padding(.vertical, 9)
            Rectangle().fill(palette.hairline).frame(height: 0.5)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Onboarding

/// The four pages before the map, restyled as signs.
///
/// Every word of the Always-location and Motion explanations is kept: they
/// are the reason the permission prompts make sense, and nothing about the
/// look is worth losing them for. What changes is the frame — a sign with
/// the page's title on it, a painted rule under it, and the two buttons as
/// plates instead of a tinted capsule and a grey link.
struct EnamelOnboardingPage: View {
    enum Step: String, CaseIterable, Identifiable {
        case welcome, location, motion, privacy
        var id: String { rawValue }
    }

    let step: Step
    /// 1 to 4, shown as painted studs rather than dots.
    var page: Int = 1
    var pages: Int = 4
    var primary: String = "Continue"
    var secondary: String?
    var onPrimary: (() -> Void)?
    var onSecondary: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    plate
                    ForEach(Array(Self.paragraphs(step).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(ReachFont.body(17))
                            .foregroundStyle(palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 16)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 24)
            }
            Spacer(minLength: 0)
            studs
            buttons
        }
        .background(palette.canvas)
    }

    private var plate: some View {
        EnamelPlate(corner: 10) {
            Text(Self.title(step))
                .font(ReachFont.display(direction, size: 30, relativeTo: .largeTitle))
                .foregroundStyle(palette.inkOnSurface)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Four studs, the current one painted. Not dots under a carousel:
    /// they look like the fixings on a sign, and the filled one is also
    /// wider, so it is never colour alone.
    private var studs: some View {
        HStack(spacing: 8) {
            ForEach(1...pages, id: \.self) { index in
                Capsule()
                    .fill(index == page ? palette.signature : palette.hairline)
                    .frame(width: index == page ? 22 : 8, height: 8)
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 14)
        .accessibilityElement()
        .accessibilityLabel("Page \(page) of \(pages)")
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            Button { onPrimary?() } label: {
                EnamelPlate(fill: palette.surface, corner: 8) {
                    Text(primary.uppercased())
                        .font(ReachFont.label(direction, size: 14))
                        .tracking(1.8)
                        .foregroundStyle(palette.inkOnSurface)
                        .padding(.vertical, 17)
                        .frame(maxWidth: .infinity)
                }
                .modifier(SinkOnPress())
            }
            .buttonStyle(SignPress())

            if let secondary {
                Button { onSecondary?() } label: {
                    Text(secondary)
                        .font(ReachFont.body(16))
                        .foregroundStyle(palette.inkDim)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 10)
    }

    static func title(_ step: Step) -> String {
        switch step {
        case .welcome: return "See how much of New York you've explored"
        case .location: return "Location, all the time"
        case .motion: return "Motion & Fitness"
        case .privacy: return "Your map stays yours"
        }
    }

    static func paragraphs(_ step: Step) -> [String] {
        switch step {
        case .welcome:
            return [
                "Reach quietly records where you go and paints it onto a map of the city, so you can see the streets you know and the blank spots you haven't been to yet.",
                "Carry your phone as usual. There's nothing to start or stop.",
            ]
        case .location:
            return [
                "To fill in your map without you opening the app, Reach needs to use your location in the background. iOS calls this \"Always\" access.",
                "Choose \"Allow While Using App\" first. iOS will then ask whether to \"Change to Always Allow\". Choose that too.",
                "To save battery, Reach turns GPS off whenever you're standing still and only turns it back on when you move.",
                "With \"While Using\" only, your map only fills in while Reach is open on screen.",
            ]
        case .motion:
            return [
                "Motion data lets Reach tell walking from riding, and notice when you've stopped so it can switch GPS off sooner.",
                "It's processed on your iPhone and never leaves it.",
            ]
        case .privacy:
            return [
                "Reach has no account, no servers and no analytics. Your location history is never sent to us or anyone else.",
                "It's stored on this iPhone, and included in your iPhone's own encrypted backups so it survives moving to a new phone.",
                "You can pause recording at any time from Settings.",
            ]
        }
    }
}
#endif

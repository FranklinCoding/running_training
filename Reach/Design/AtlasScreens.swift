#if DEBUG
import ReachCore
import SwiftUI

// MARK: - Direction C: Atlas
//
// Idea: a paper map sheet you fill in by walking.
//
// Before anyone had a phone, New Yorkers found their way with a folded
// Hagstrom sheet, worn soft at the creases. Explored ground is printed on
// it: a red ink wash with hatching, the way a surveyor marks a surveyed
// block. The chrome is map furniture — a legend box, a scale bar, a rubber
// stamp, register marks — so there is no "card" anywhere on the screen.

private let palette = Palette.atlas
private let direction = DesignDirection.atlas

private func county(_ boroughID: String) -> String {
    switch boroughID {
    case "manhattan": return "NEW YORK COUNTY"
    case "brooklyn": return "KINGS COUNTY"
    case "queens": return "QUEENS COUNTY"
    case "bronx": return "BRONX COUNTY"
    case "staten-island": return "RICHMOND COUNTY"
    default: return ""
    }
}

/// A printed box: paper fill, a rule outside and a hairline inside it.
struct PrintedBox<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .background(palette.canvas.opacity(0.94))
            .overlay(Rectangle().strokeBorder(palette.ink.opacity(0.75), lineWidth: 1.5))
            .overlay(Rectangle().inset(by: 4).strokeBorder(palette.ink.opacity(0.35), lineWidth: 0.75))
    }
}

/// Crop marks at the corners of a printed figure.
private struct RegisterMarks: View {
    var body: some View {
        GeometryReader { geometry in
            let length: CGFloat = 12
            Path { path in
                let w = geometry.size.width, h = geometry.size.height
                for (x, y, dx, dy) in [(0.0, 0.0, 1.0, 1.0), (w, 0.0, -1.0, 1.0),
                                       (0.0, h, 1.0, -1.0), (w, h, -1.0, -1.0)] {
                    path.move(to: CGPoint(x: x, y: y + dy * length))
                    path.addLine(to: CGPoint(x: x, y: y))
                    path.addLine(to: CGPoint(x: x + dx * length, y: y))
                }
            }
            .stroke(palette.ink.opacity(0.55), lineWidth: 1)
        }
    }
}

/// The explored cells of one borough, printed as ink on paper. Not map
/// tiles: the shape of where you have been, on its own.
struct InkHexField: View {
    let centres: [GeoCoordinate]

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            guard centres.count > 1 else { return }
            let latitudes = centres.map(\.latitude)
            let longitudes = centres.map(\.longitude)
            let midLatitude = (latitudes.min()! + latitudes.max()!) / 2
            let metresPerDegreeLatitude = 111_320.0
            let metresPerDegreeLongitude = metresPerDegreeLatitude * cos(midLatitude * .pi / 180)

            let widthMetres = max(1, (longitudes.max()! - longitudes.min()!) * metresPerDegreeLongitude)
            let heightMetres = max(1, (latitudes.max()! - latitudes.min()!) * metresPerDegreeLatitude)
            let inset: CGFloat = 18
            let scale = min((size.width - inset * 2) / widthMetres,
                            (size.height - inset * 2) / heightMetres)
            let offsetX = (size.width - widthMetres * scale) / 2
            let offsetY = (size.height - heightMetres * scale) / 2
            // One cell is about 43 m across the corners.
            let radius = max(0.9, 21.5 * scale)

            var path = Path()
            for centre in centres {
                let x = offsetX + (centre.longitude - longitudes.min()!) * metresPerDegreeLongitude * scale
                let y = offsetY + (latitudes.max()! - centre.latitude) * metresPerDegreeLatitude * scale
                path.addEllipse(in: CGRect(x: x - radius, y: y - radius,
                                           width: radius * 2, height: radius * 2))
            }
            context.fill(path, with: .color(palette.signature.opacity(0.85)))
        }
        .accessibilityHidden(true)
    }
}

/// Dotted leaders, the way a map index runs a name out to its number.
private struct Leaders: View {
    var body: some View {
        Rectangle()
            .fill(.clear)
            .frame(height: 6)
            .overlay(alignment: .bottom) {
                Line()
                    .stroke(style: StrokeStyle(lineWidth: 1, dash: [1, 3]))
                    .foregroundStyle(palette.ink.opacity(0.4))
                    .frame(height: 1)
            }
    }
}

private struct Line: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

// MARK: Map

struct AtlasMapScreen: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let data: DesignPreviewData
    let coverage: CoverageModel
    let isRecording: Bool
    @State private var section = PreviewSection.map

    var body: some View {
        DesignMapView(overlay: coverage.overlay,
                      revision: coverage.revision,
                      treatment: .atlas(dark: scheme == .dark))
            .ignoresSafeArea()
            .overlay(alignment: .topTrailing) { stamp.padding(.trailing, 18).padding(.top, 10) }
            .overlay(alignment: .bottomLeading) { legend.padding(.leading, 16).padding(.bottom, 54) }
            // The scale bar is map furniture, not information: at
            // accessibility sizes the legend needs the room more.
            .overlay(alignment: .bottomTrailing) {
                if !dynamicTypeSize.isAccessibilitySize {
                    scaleBar.padding(.trailing, 16).padding(.bottom, 60)
                }
            }
            .overlay(alignment: .bottom) { tabs }
    }

    private var stamp: some View {
        VStack(spacing: 2) {
            Text(isRecording ? "RECORDING" : "NOT RECORDING")
                .font(ReachFont.label(direction, size: 13))
                .tracking(2.5)
            Text(Date().formatted(.dateTime.day().month(.abbreviated).year()).uppercased())
                .font(ReachFont.label(direction, size: 9))
                .tracking(1.6)
                .opacity(0.8)
        }
        .foregroundStyle(isRecording ? palette.signature : palette.inkDim)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .overlay {
            Rectangle()
                .strokeBorder(isRecording ? palette.signature : palette.inkDim, lineWidth: 2)
        }
        .rotationEffect(.degrees(-6))
        .opacity(0.9)
        .compactControl()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isRecording ? "Recording" : "Not recording")
    }

    @ViewBuilder
    private var legend: some View {
        PrintedBox {
            VStack(alignment: .leading, spacing: 0) {
                Text("EXPLORED")
                    .font(ReachFont.label(direction, size: 10))
                    .tracking(2.2)
                    .foregroundStyle(palette.inkDim)

                if data.totalCells == 0 {
                    Text("Nothing printed yet.")
                        .font(ReachFont.display(direction, size: 24, relativeTo: .title2))
                        .foregroundStyle(palette.ink)
                        .padding(.top, 2)
                    Text("Walk a block and the sheet starts filling in.")
                        .font(ReachFont.body(14))
                        .foregroundStyle(palette.inkDim)
                        .padding(.top, 4)
                        .frame(maxWidth: 220, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(Figures.area(squareMetres: data.squareMetres).value)
                            .font(ReachFont.display(direction, size: 46))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                            .heroNumeral()
                        Text("km²")
                            .font(ReachFont.display(direction, size: 18, bold: false, relativeTo: .title3))
                            .foregroundStyle(palette.inkDim)
                    }
                    HStack(spacing: 7) {
                        hatchSwatch
                        Text("\(Figures.count(data.totalCells)) hexagons walked")
                            .font(ReachFont.body(13))
                            .foregroundStyle(palette.inkDim)
                    }
                    .padding(.top, 3)

                    if let latest = data.latest {
                        Text("\(latest.hexagons) new in \(latest.neighborhood), \(latest.when()).")
                            .font(ReachFont.body(13).italic())
                            .foregroundStyle(palette.ink.opacity(0.75))
                            .padding(.top, 7)
                            .frame(maxWidth: 230, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 13)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(Figures.area(squareMetres: data.squareMetres).value) square kilometres explored, \(Figures.count(data.totalCells)) hexagons")
    }

    private var hatchSwatch: some View {
        Rectangle()
            .fill(palette.signature.opacity(0.22))
            .frame(width: 22, height: 13)
            .overlay {
                Canvas { context, size in
                    var path = Path()
                    var x = -size.height
                    while x < size.width {
                        path.move(to: CGPoint(x: x, y: size.height))
                        path.addLine(to: CGPoint(x: x + size.height, y: 0))
                        x += 3.5
                    }
                    context.stroke(path, with: .color(palette.signature.opacity(0.8)), lineWidth: 0.8)
                }
            }
            .overlay(Rectangle().strokeBorder(palette.ink.opacity(0.5), lineWidth: 0.75))
    }

    /// Map furniture rather than a control: it tells you how big a block is.
    private var scaleBar: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 0) {
                Rectangle().fill(palette.ink.opacity(0.8)).frame(width: 30, height: 5)
                Rectangle().fill(palette.canvas.opacity(0.9)).frame(width: 30, height: 5)
                    .overlay(Rectangle().strokeBorder(palette.ink.opacity(0.8), lineWidth: 1))
            }
            Text("0        1 km")
                .font(ReachFont.label(direction, size: 9))
                .tracking(0.5)
                .foregroundStyle(palette.ink.opacity(0.8))
        }
        .accessibilityHidden(true)
    }

    /// The direction's navigation: index tabs along the bottom edge of the
    /// sheet, like a folded map's panels.
    private var tabs: some View {
        HStack(spacing: 6) {
            ForEach(PreviewSection.allCases) { item in
                let active = item == section
                Button { section = item } label: {
                    Text(item.name)
                        .font(ReachFont.display(direction, size: 14, bold: active, relativeTo: .subheadline))
                        .foregroundStyle(active ? palette.ink : palette.inkDim)
                        .padding(.horizontal, 18)
                        .padding(.top, 9)
                        .padding(.bottom, 14)
                        .background {
                            UnevenRoundedRectangle(topLeadingRadius: 7, topTrailingRadius: 7)
                                .fill(active ? palette.canvas : palette.surface)
                                .overlay {
                                    UnevenRoundedRectangle(topLeadingRadius: 7, topTrailingRadius: 7)
                                        .strokeBorder(palette.ink.opacity(active ? 0.7 : 0.35), lineWidth: 1)
                                }
                        }
                }
                .buttonStyle(PressStyle())
            }
            Spacer()
        }
        .padding(.leading, 12)
    }
}

// MARK: Borough

struct AtlasBoroughScreen: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let progress: PreviewGeography.BoroughProgress
    let centres: [GeoCoordinate]
    let sheetNumber: Int
    let sheetCount: Int

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                titleBlock
                figure
                legendLine
                index
                footnote
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 28)
        }
        .background(palette.canvas)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(progress.name)
                .font(ReachFont.display(direction, size: 42))
                .foregroundStyle(palette.ink)
            Rectangle()
                .fill(palette.ink.opacity(0.8))
                .frame(height: 2)
                .padding(.top, 4)
            HStack {
                Text(county(progress.id))
                Spacer()
                Text("SHEET \(sheetNumber) OF \(sheetCount)")
            }
            .font(ReachFont.label(direction, size: 10))
            .tracking(2)
            .foregroundStyle(palette.inkDim)
            .padding(.top, 5)
        }
        .padding(.top, 10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(progress.name), sheet \(sheetNumber) of \(sheetCount)")
    }

    private var figure: some View {
        InkHexField(centres: centres)
            .frame(height: 260)
            .frame(maxWidth: .infinity)
            .background(palette.surface.opacity(0.55))
            .overlay(Rectangle().strokeBorder(palette.hairline, lineWidth: 1))
            .overlay { RegisterMarks() }
            .padding(.top, 18)
    }

    private var legendLine: some View {
        // Side by side, until the type is big enough that the counts have to
        // go under the figure they belong to.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
        return layout {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Figures.percent(progress.fraction))
                    .font(ReachFont.display(direction, size: 52))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .heroNumeral()
                    .layoutPriority(1)
                Text("%")
                    .font(ReachFont.display(direction, size: 20, bold: false, relativeTo: .title2))
                    .foregroundStyle(palette.inkDim)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(Figures.count(progress.hexagons)) of \(Figures.count(progress.borough.hexagonTotal)) hexagons")
                    .font(ReachFont.body(13))
                    .foregroundStyle(palette.inkDim)
                if progress.hexagonsThisWeek > 0 {
                    Text("+\(Figures.count(progress.hexagonsThisWeek)) this week")
                        .font(ReachFont.body(13, weight: .semibold))
                        .foregroundStyle(palette.support)
                }
            }
        }
        .padding(.top, 14)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(Figures.percent(progress.fraction)) percent walked, \(Figures.count(progress.hexagons)) of \(Figures.count(progress.borough.hexagonTotal)) hexagons")
    }

    private var index: some View {
        VStack(spacing: 0) {
            Rectangle().fill(palette.ink.opacity(0.8)).frame(height: 1.5)
            Rectangle().fill(palette.ink.opacity(0.8)).frame(height: 0.75).padding(.top, 2)

            ForEach(progress.neighborhoods) { area in
                let walked = area.hexagons > 0
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(area.name)
                        .font(ReachFont.display(direction, size: 16, bold: false, relativeTo: .body))
                        .foregroundStyle(walked ? palette.ink : palette.inkDim)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                    // The leaders are what makes it an index. They are also
                    // the first thing that can go when a name needs the room.
                    if typeSize.isAccessibilitySize {
                        Spacer(minLength: 8)
                    } else {
                        Leaders()
                    }
                    Text(walked ? "\(Figures.percent(area.fraction))%" : "not yet")
                        .font(walked ? ReachFont.display(direction, size: 16, relativeTo: .body)
                                     : ReachFont.body(13).italic())
                        .foregroundStyle(walked ? palette.ink : palette.inkDim)
                }
                .padding(.vertical, 9)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(walked
                                    ? "\(area.name), \(Figures.percent(area.fraction)) percent"
                                    : "\(area.name), not walked yet")
                if area.id != progress.neighborhoods.last?.id {
                    Rectangle().fill(palette.hairline).frame(height: 0.5)
                }
            }
        }
        .padding(.top, 18)
    }

    @ViewBuilder
    private var footnote: some View {
        if let nearest = progress.nearestUnvisited {
            VStack(alignment: .leading, spacing: 0) {
                Rectangle().fill(palette.ink.opacity(0.8)).frame(height: 1.5)
                Text("Nearest blank: \(nearest.name), \(distanceLine(progress, uppercased: false)).")
                    .font(ReachFont.body(14).italic())
                    .foregroundStyle(palette.ink.opacity(0.8))
                    .padding(.top, 8)
            }
            .padding(.top, 16)
        }
    }
}
#endif

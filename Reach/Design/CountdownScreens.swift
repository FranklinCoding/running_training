#if DEBUG
import ReachCore
import SwiftUI

// MARK: - Direction B: Countdown
//
// Idea: the city as an arrivals board.
//
// Borrowed from the thing every New Yorker stares at twice a day: the amber
// countdown clock on the platform and the board in the ferry terminal.
// Numbers are the artwork. Everything is a readout in tabular mono, aligned
// to a column rule, and the map is a window inside the instrument rather
// than the wallpaper behind it. The board stays dark in both appearances,
// the way a real one does; the chrome around it changes.

private let palette = Palette.countdown
private let direction = DesignDirection.countdown

/// The instrument: a dark panel with hairline rules.
struct Board<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            }
    }
}

private struct Rule: View {
    var color: Color = Color.white.opacity(0.10)
    var body: some View { Rectangle().fill(color).frame(height: 1) }
}

/// One line of the board: label on the left, numbers right-aligned on the
/// column rule so digits never move between rows.
private struct BoardRow: View {
    var label: String
    var value: String
    var detail: String?
    var tint: Color = palette.inkOnSurface
    var dim: Bool = false

    var body: some View {
        HStack(spacing: 10) {
            Text(label.uppercased())
                .font(ReachFont.label(direction, size: 11))
                .tracking(1.2)
                .foregroundStyle(palette.inkOnSurfaceDim)
                .frame(width: 58, alignment: .leading)
            Text(value)
                .font(ReachFont.display(direction, size: 15, bold: false, relativeTo: .body))
                .foregroundStyle(dim ? palette.inkOnSurfaceDim : palette.inkOnSurface)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 8)
            if let detail {
                Text(detail)
                    .font(ReachFont.display(direction, size: 15, relativeTo: .body))
                    .foregroundStyle(tint)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Map

struct CountdownMapScreen: View {
    @Environment(\.colorScheme) private var scheme
    let data: DesignPreviewData
    let coverage: CoverageModel
    let isRecording: Bool
    @State private var section = PreviewSection.map

    var body: some View {
        VStack(spacing: 10) {
            header
            Board {
                VStack(spacing: 0) {
                    readout
                    Rule()
                    DesignMapView(overlay: coverage.overlay,
                                  revision: coverage.revision,
                                  treatment: .countdown(dark: scheme == .dark))
                        .frame(maxHeight: .infinity)
                    Rule()
                    rows
                }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .background(palette.canvas)
    }

    /// The direction's navigation: words on a rule, one lit.
    private var header: some View {
        HStack(spacing: 18) {
            ForEach(PreviewSection.allCases) { item in
                let active = item == section
                Button { section = item } label: {
                    VStack(spacing: 5) {
                        Text(item.name.uppercased())
                            .font(ReachFont.label(direction, size: 12))
                            .tracking(1.6)
                            .foregroundStyle(active ? palette.signature : palette.inkDim)
                        Rectangle()
                            .fill(active ? palette.signature : .clear)
                            .frame(height: 2)
                    }
                    .fixedSize()
                }
                .buttonStyle(PressStyle())
            }
            Spacer()
            HStack(spacing: 6) {
                Circle()
                    .fill(isRecording ? palette.live : palette.inkDim)
                    .frame(width: 7, height: 7)
                Text(isRecording ? "REC" : "OFF")
                    .font(ReachFont.label(direction, size: 12))
                    .tracking(1.4)
                    .foregroundStyle(isRecording ? palette.live : palette.inkDim)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(isRecording ? "Recording" : "Not recording")
        }
        .padding(.horizontal, 6)
    }

    @ViewBuilder
    private var readout: some View {
        if data.totalCells == 0 {
            VStack(alignment: .leading, spacing: 6) {
                Text("NO ARRIVALS")
                    .font(ReachFont.label(direction, size: 12))
                    .tracking(2)
                    .foregroundStyle(palette.signature)
                Text("Nothing on the board yet. Walk a block and it starts counting.")
                    .font(ReachFont.body(15))
                    .foregroundStyle(palette.inkOnSurfaceDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
        } else {
            HStack(alignment: .lastTextBaseline, spacing: 10) {
                Text(Figures.area(squareMetres: data.squareMetres).value)
                    .font(ReachFont.display(direction, size: 58))
                    .foregroundStyle(palette.signature)
                    .lineLimit(1)
                    .heroNumeral()
                VStack(alignment: .leading, spacing: 2) {
                    Text("KM²")
                        .font(ReachFont.label(direction, size: 13))
                        .tracking(1.4)
                        .foregroundStyle(palette.signature.opacity(0.8))
                    Text("EXPLORED")
                        .font(ReachFont.label(direction, size: 11))
                        .tracking(1.4)
                        .foregroundStyle(palette.inkOnSurfaceDim)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(Figures.count(data.totalCells))
                        .font(ReachFont.display(direction, size: 17, relativeTo: .title3))
                        .foregroundStyle(palette.inkOnSurface)
                    Text("HEXAGONS")
                        .font(ReachFont.label(direction, size: 10))
                        .tracking(1.2)
                        .foregroundStyle(palette.inkOnSurfaceDim)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 12)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(Figures.area(squareMetres: data.squareMetres).value) square kilometres explored, \(Figures.count(data.totalCells)) hexagons")
        }
    }

    @ViewBuilder
    private var rows: some View {
        if let latest = data.latest, data.totalCells > 0 {
            BoardRow(label: "Last",
                     value: latest.neighborhood,
                     detail: "+\(latest.hexagons)",
                     tint: palette.support)
            Rule()
        }
        if let busiest = data.busiestBorough, let nearest = busiest.nearestUnvisited {
            BoardRow(label: "Next",
                     value: nearest.name,
                     detail: distanceLine(busiest),
                     tint: palette.inkOnSurfaceDim,
                     dim: true)
        }
    }
}

// MARK: Borough

struct CountdownBoroughScreen: View {
    let progress: PreviewGeography.BoroughProgress
    // The columns grow with the text, or the numbers lose their digits.
    @ScaledMetric(relativeTo: .body) private var hexColumn: CGFloat = 60
    @ScaledMetric(relativeTo: .body) private var percentColumn: CGFloat = 56
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 10) {
            Board {
                VStack(spacing: 0) {
                    headline
                    Rule(color: palette.signature.opacity(0.45))
                    columns
                    Rule()
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(progress.neighborhoods) { area in
                                row(area)
                                Rule(color: .white.opacity(0.06))
                            }
                        }
                    }
                    Rule(color: palette.signature.opacity(0.45))
                    footer
                }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .padding(10)
        .background(palette.canvas)
    }

    private var headline: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(progress.name.uppercased())
                    .font(ReachFont.label(direction, size: 14))
                    .tracking(2.2)
                    .foregroundStyle(palette.inkOnSurface)
                Spacer()
                Text(progress.borough.abbreviation)
                    .font(ReachFont.label(direction, size: 12))
                    .tracking(1.2)
                    .foregroundStyle(BoroughColor.color(for: progress.id))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .overlay(Rectangle().strokeBorder(BoroughColor.color(for: progress.id), lineWidth: 1))
            }
            .padding(.bottom, 10)

            // The week's count sits beside the hero, and drops below it when
            // the type is too big for both to share a line.
            let thisWeek = progress.hexagonsThisWeek > 0
                ? Text("+\(Figures.count(progress.hexagonsThisWeek)) THIS WEEK")
                    .font(ReachFont.label(direction, size: 11))
                    .tracking(1.2)
                    .foregroundStyle(palette.support)
                : nil

            HStack(alignment: .lastTextBaseline, spacing: 8) {
                Text(Figures.percent(progress.fraction))
                    .font(ReachFont.display(direction, size: 66))
                    .foregroundStyle(palette.signature)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .heroNumeral()
                    .layoutPriority(1)
                Text("%")
                    .font(ReachFont.display(direction, size: 24, relativeTo: .title))
                    .foregroundStyle(palette.signature.opacity(0.75))
                Spacer()
                if !typeSize.isAccessibilitySize { thisWeek }
            }
            if typeSize.isAccessibilitySize { thisWeek?.padding(.top, 4) }

            Text("\(Figures.count(progress.hexagons)) OF \(Figures.count(progress.borough.hexagonTotal)) HEXAGONS · \(Figures.area(squareMetres: progress.squareKilometres * 1_000_000).value) \(Figures.area(squareMetres: progress.squareKilometres * 1_000_000).symbol)")
                .font(ReachFont.label(direction, size: 11))
                .tracking(1.1)
                .foregroundStyle(palette.inkOnSurfaceDim)
                .lineLimit(2)
                .padding(.top, 4)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 14)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(progress.name), \(Figures.percent(progress.fraction)) percent walked")
    }

    private var columns: some View {
        HStack {
            Text("NEIGHBORHOOD")
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Spacer()
            // Two columns will not fit beside a name at accessibility sizes,
            // so the raw count goes and the percentage stays.
            if !typeSize.isAccessibilitySize {
                Text("HEX")
                    .frame(width: hexColumn, alignment: .trailing)
            }
            Text("%")
                .frame(width: percentColumn, alignment: .trailing)
        }
        .font(ReachFont.label(direction, size: 10))
        .tracking(1.3)
        .foregroundStyle(palette.inkOnSurfaceDim)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .accessibilityHidden(true)
    }

    private func row(_ area: PreviewGeography.NeighborhoodProgress) -> some View {
        let walked = area.hexagons > 0
        return VStack(spacing: 0) {
            HStack {
                Text(area.name)
                    .font(ReachFont.display(direction, size: 15, bold: false, relativeTo: .body))
                    .foregroundStyle(walked ? palette.inkOnSurface : palette.inkOnSurfaceDim)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Spacer(minLength: 8)
                if !typeSize.isAccessibilitySize {
                    Text(walked ? Figures.count(area.hexagons) : "—")
                        .font(ReachFont.display(direction, size: 15, bold: false, relativeTo: .body))
                        .foregroundStyle(walked ? palette.inkOnSurface : palette.inkOnSurfaceDim)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(width: hexColumn, alignment: .trailing)
                }
                Text(walked ? Figures.percent(area.fraction) : "—")
                    .font(ReachFont.display(direction, size: 15, relativeTo: .body))
                    .foregroundStyle(walked ? palette.signature : palette.inkOnSurfaceDim)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(width: percentColumn, alignment: .trailing)
            }
            .padding(.horizontal, 16)
            .frame(height: 38)

            // The bar is under the row, the width of the number it belongs to.
            GeometryReader { geometry in
                Rectangle()
                    .fill(palette.signature.opacity(walked ? 0.75 : 0))
                    .frame(width: max(walked ? 2 : 0, geometry.size.width * area.fraction), height: 2)
            }
            .frame(height: 2)
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(walked
                            ? "\(area.name), \(Figures.count(area.hexagons)) hexagons, \(Figures.percent(area.fraction)) percent"
                            : "\(area.name), not walked yet")
    }

    @ViewBuilder
    private var footer: some View {
        if let nearest = progress.nearestUnvisited {
            HStack(spacing: 10) {
                Text("NEXT")
                    .font(ReachFont.label(direction, size: 11))
                    .tracking(1.4)
                    .foregroundStyle(palette.support)
                Text(nearest.name)
                    .font(ReachFont.display(direction, size: 15, relativeTo: .body))
                    .foregroundStyle(palette.inkOnSurface)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 8)
                // How far it is matters less than which one it is.
                if !typeSize.isAccessibilitySize {
                    Text(distanceLine(progress))
                        .font(ReachFont.display(direction, size: 13, bold: false, relativeTo: .footnote))
                        .foregroundStyle(palette.inkOnSurfaceDim)
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 46)
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Nearest unwalked: \(nearest.name), \(distanceLine(progress, uppercased: false))")
        }
    }
}
#endif

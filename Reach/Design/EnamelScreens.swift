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

/// A sign plate: painted field, keyline set in from the edge.
struct EnamelPlate<Content: View>: View {
    var fill: Color = palette.surface
    var keyline: Color = .white.opacity(0.92)
    var corner: CGFloat = 8
    @ViewBuilder var content: Content

    var body: some View {
        content
            .background(fill, in: RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: corner - 3, style: .continuous)
                    .inset(by: 5)
                    .strokeBorder(keyline, lineWidth: 1.5)
            }
    }
}

// MARK: Map

struct EnamelMapScreen: View {
    @Environment(\.colorScheme) private var scheme
    let data: DesignPreviewData
    let coverage: CoverageModel
    let isRecording: Bool
    @State private var section = PreviewSection.map
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var railWidth: CGFloat = 52
    @ScaledMetric(relativeTo: .caption) private var railHeight: CGFloat = 46

    var body: some View {
        DesignMapView(overlay: coverage.overlay,
                      revision: coverage.revision,
                      treatment: .enamel(dark: scheme == .dark))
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
            }
    }

    private var lamp: some View {
        EnamelPlate {
            HStack(spacing: 8) {
                Circle()
                    .fill(isRecording ? palette.support : Color.white.opacity(0.25))
                    .frame(width: 10, height: 10)
                    .overlay(Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1))
                    .shadow(color: isRecording ? palette.support.opacity(0.9) : .clear, radius: 5)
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
                            Text(Figures.squareKilometres(data.squareKilometres))
                                .font(ReachFont.display(direction, size: 62))
                                .foregroundStyle(palette.inkOnSurface)
                                .lineLimit(1)
                                .fixedSize()
                                .heroNumeral()
                            Text("KM²")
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
            .accessibilityLabel("\(Figures.squareKilometres(data.squareKilometres)) square kilometres explored, \(Figures.count(data.totalCells)) hexagons")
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
                        .foregroundStyle(active ? Color(hex: 0x14201C) : palette.inkOnSurface)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, lying ? 14 : 0)
                        .frame(width: lying ? nil : railWidth, height: railHeight)
                        .background(active ? palette.support : palette.surface)
                }
                .buttonStyle(PressStyle())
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

struct EnamelBoroughScreen: View {
    let progress: PreviewGeography.BoroughProgress

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                headline
                ForEach(progress.neighborhoods) { area in
                    row(area)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(palette.canvas)
        .safeAreaInset(edge: .bottom) { next }
    }

    private var headline: some View {
        EnamelPlate(corner: 10) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(progress.name.uppercased())
                        .font(ReachFont.display(direction, size: 34))
                        .tracking(0.5)
                        .foregroundStyle(palette.inkOnSurface)
                    Spacer()
                    Text(progress.borough.abbreviation)
                        .font(ReachFont.label(direction, size: 13))
                        .tracking(1)
                        .foregroundStyle(palette.inkOnSurface)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .overlay(Rectangle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
                }
                .padding(.bottom, 14)

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(Figures.percent(progress.fraction))
                        .font(ReachFont.display(direction, size: 76))
                        .foregroundStyle(palette.inkOnSurface)
                        .lineLimit(1)
                        .heroNumeral()
                    Text("%")
                        .font(ReachFont.display(direction, size: 28, relativeTo: .title))
                        .foregroundStyle(palette.inkOnSurface.opacity(0.85))
                }

                Text("\(Figures.count(progress.hexagons)) OF \(Figures.count(progress.borough.hexagonTotal)) HEXAGONS")
                    .font(ReachFont.label(direction, size: 11))
                    .tracking(1.2)
                    .foregroundStyle(palette.inkOnSurfaceDim)
                    .padding(.top, 2)

                if progress.hexagonsThisWeek > 0 {
                    Text("+\(Figures.count(progress.hexagonsThisWeek)) THIS WEEK")
                        .font(ReachFont.label(direction, size: 11))
                        .tracking(1.2)
                        .foregroundStyle(palette.support)
                        .padding(.top, 8)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(progress.name), \(Figures.percent(progress.fraction)) percent walked, \(Figures.count(progress.hexagons)) of \(Figures.count(progress.borough.hexagonTotal)) hexagons")
    }

    /// The painted stripe across the plate is the progress bar. Every row
    /// also prints its number, so the colour is never doing the work alone.
    @ViewBuilder
    private func row(_ area: PreviewGeography.NeighborhoodProgress) -> some View {
        if area.hexagons > 0 {
            walkedRow(area)
        } else {
            // Not a plate: nothing has been painted here yet.
            HStack {
                Text(area.name)
                    .font(ReachFont.body(15))
                    .foregroundStyle(palette.inkDim)
                Spacer()
                Text("not yet")
                    .font(ReachFont.body(13))
                    .foregroundStyle(palette.inkDim.opacity(0.8))
            }
            .padding(.horizontal, 6)
            .frame(height: 34)
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.hairline).frame(height: 0.5)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(area.name), not walked yet")
        }
    }

    private func walkedRow(_ area: PreviewGeography.NeighborhoodProgress) -> some View {
        let walked = true
        return EnamelPlate(fill: palette.surface,
                           keyline: .white.opacity(0.9),
                           corner: 6) {
            HStack(spacing: 12) {
                Text(area.name.uppercased())
                    .font(ReachFont.label(direction, size: 14))
                    .tracking(0.8)
                    .foregroundStyle(walked ? palette.inkOnSurface : palette.inkOnSurface.opacity(0.55))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 8)
                Text(walked ? "\(Figures.percent(area.fraction))%" : "—")
                    .font(ReachFont.display(direction, size: 17, relativeTo: .body))
                    .foregroundStyle(walked ? palette.inkOnSurface : palette.inkOnSurface.opacity(0.5))
            }
            .padding(.horizontal, 18)
            .frame(height: 54)
            .background(alignment: .leading) {
                GeometryReader { geometry in
                    Rectangle()
                        .fill(palette.support.opacity(walked ? 0.22 : 0))
                        .frame(width: geometry.size.width * area.fraction)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(area.name), \(Figures.percent(area.fraction)) percent, \(Figures.count(area.hexagons)) hexagons")
    }

    @ViewBuilder
    private var next: some View {
        if let nearest = progress.nearestUnvisited {
            EnamelPlate(fill: palette.support, keyline: palette.surface.opacity(0.85), corner: 8) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("NEAREST BLANK")
                            .font(ReachFont.label(direction, size: 10))
                            .tracking(1.6)
                            .foregroundStyle(Color(hex: 0x14201C).opacity(0.65))
                        Text(nearest.name.uppercased())
                            .font(ReachFont.display(direction, size: 20, relativeTo: .title3))
                            .foregroundStyle(Color(hex: 0x14201C))
                    }
                    Spacer()
                    Text(distanceLine(progress))
                        .font(ReachFont.label(direction, size: 11))
                        .tracking(1)
                        .foregroundStyle(Color(hex: 0x14201C).opacity(0.75))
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
        }
    }
}

/// "1.9 KM NORTH-WEST", shared by all three directions.
func distanceLine(_ progress: PreviewGeography.BoroughProgress, uppercased: Bool = true) -> String {
    guard let metres = progress.nearestUnvisitedDistance,
          let bearing = progress.nearestUnvisitedBearing else { return "" }
    let km = String(format: metres < 10_000 ? "%.1f" : "%.0f", metres / 1_000)
    let line = "\(km) km \(PreviewGeography.compassPoint(bearing))"
    return uppercased ? line.uppercased() : line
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

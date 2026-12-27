import MapKit
import ReachCore
import SwiftUI

private let palette = Palette.enamel
private let direction = DesignDirection.enamel

/// The map: the streets you have walked, painted on the city.
struct EnamelMapScreen: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var section: EnamelSection
    let summary: ExploredSummary
    let routes: WalkedRoutes
    let isRecording: Bool
    /// Whether location has been allowed. The dot and the button only
    /// appear once it has: offering "find me" before then would be a
    /// button that can only fail.
    var canFindMe: Bool = false
    /// Where you have been, against the city's own boundaries. The map
    /// shows no share of the city while what it draws and what it counts
    /// are about to part company; see `EnamelApp`.
    var progress: ExploredProgress?
    /// Where to open. Nil means "wherever the walking is", which is what
    /// the app wants; the preview harness passes fixed regions.
    var region: MKCoordinateRegion?
    @State private var barHeight: CGFloat = 0
    @State private var following: MKUserTrackingMode = .none

    var body: some View {
        ZStack {
            palette.canvas.ignoresSafeArea()
            // The map is only put up once there is something for the layer
            // to draw. MapKit stops asking a renderer whose first draw
            // produced nothing, so a map shown with an empty overlay is a
            // map whose ribbon never arrives.
            if let overlay = routes.overlay {
                SoftMapView(overlay: overlay,
                            revision: routes.revision,
                            paint: scheme == .dark ? .night : .day,
                            dark: scheme == .dark,
                            region: region ?? opening(overlay),
                            // Pushes Apple's logo and Legal link up above
                            // the readout instead of letting the sign
                            // cover them.
                            bottomInset: barHeight,
                            showsUser: canFindMe,
                            following: $following)
                    .ignoresSafeArea()
            }
        }
        .overlay(alignment: .topLeading) { lamp.padding(.horizontal, 16).padding(.top, 8) }
        .overlay(alignment: .topTrailing) {
            if canFindMe, routes.overlay != nil {
                findMe.padding(.horizontal, 16).padding(.top, 8)
            }
        }
        .overlay(alignment: .bottom) { bottom }
        .task {
            if routes.overlay == nil { await routes.load() }
            routes.watch()
        }
        .onDisappear { routes.rest() }
    }

    /// Opens on the ground you have walked, rather than on a fixed point
    /// in the city that might be nowhere near it.
    ///
    /// The lines come first, because they are what is drawn. Failing those
    /// — a store with no joinable fixes in it, which an old recording can
    /// be — the counted cells still say where you were.
    private func opening(_ overlay: SoftOverlay) -> MKCoordinateRegion {
        if let rect = overlay.walkedRect {
            var region = MKCoordinateRegion(rect)
            // Room around the edges, and never so tight that one short
            // walk fills the screen with a single street.
            region.span.latitudeDelta = max(region.span.latitudeDelta * 1.35, 0.012)
            region.span.longitudeDelta = max(region.span.longitudeDelta * 1.35, 0.012)
            return region
        }
        if let centre = summary.centre {
            let span = max(summary.spanDegrees * 1.5, 0.012)
            return MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: centre.latitude,
                                               longitude: centre.longitude),
                span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span))
        }
        // Nothing recorded at all: the middle of the city it is about.
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 40.6782, longitude: -73.9742),
            span: MKCoordinateSpan(latitudeDelta: 0.075, longitudeDelta: 0.075))
    }

    // MARK: The lamp

    /// The recording light. Not yellow: yellow means new ground.
    private var lamp: some View {
        EnamelPlate(corner: 6) {
            HStack(spacing: 7) {
                Circle()
                    .fill(isRecording ? palette.live : palette.inkOnSurfaceDim)
                    .frame(width: 8, height: 8)
                Text(isRecording ? "RECORDING" : "PAUSED")
                    .font(ReachFont.label(direction, size: 11))
                    .tracking(1.3)
                    .foregroundStyle(palette.inkOnSurface)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isRecording ? "Recording" : "Not recording")
    }

    // MARK: Find me

    /// Centres on where you are, and keeps up if you ask twice. A sign
    /// like everything else on this screen, because Apple's own button is
    /// a grey glass square that belongs to a different app.
    ///
    /// Pressed once it follows you; pressed again it follows your heading
    /// too; panning the map lets go, which MapKit does by itself and tells
    /// us about.
    private var findMe: some View {
        Button {
            switch following {
            case .none: following = .follow
            case .follow: following = .followWithHeading
            default: following = .none
            }
        } label: {
            EnamelPlate(corner: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(following == .none ? palette.inkOnSurface : palette.live)
                    .frame(width: 38, height: 34)
            }
        }
        .buttonStyle(SignPress())
        .accessibilityLabel(following == .none ? "Find me" : "Following you")
        .accessibilityHint(following == .none
                           ? "Centres the map on where you are"
                           : "Stops following")
    }

    private var symbol: String {
        switch following {
        case .follow: return "location.fill"
        case .followWithHeading: return "location.north.line.fill"
        default: return "location"
        }
    }

    // MARK: The readout

    private var bottom: some View {
        // Side by side normally. At accessibility sizes neither fits
        // beside the other, so the rail goes under the sign.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .bottom, spacing: 10))
        return layout {
            readout
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            EnamelRail(section: $section)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .background {
            GeometryReader { proxy in
                Color.clear.onAppear { barHeight = proxy.size.height }
                    .onChange(of: proxy.size.height) { _, height in barHeight = height }
            }
        }
    }

    @ViewBuilder
    private var readout: some View {
        VStack(alignment: .leading, spacing: 8) {
            // New ground, the one thing yellow is for: how much, and now
            // where. The name is the city's own — the neighbourhood the
            // hexagon's centre falls in, by the 2020 boundaries — so it is
            // a fact rather than a guess.
            if let latest = summary.latest, summary.hasWalked, latest.hexagons > 0,
               Calendar.autoupdatingCurrent.isDateInToday(latest.date) {
                EnamelPlate(fill: palette.support, keyline: palette.surface.opacity(0.85), corner: 6) {
                    Text(newTodayLine(latest.hexagons))
                        .font(ReachFont.label(direction, size: 12))
                        .tracking(1.3)
                        .foregroundStyle(Color(hex: 0x14201C))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                }
                .accessibilityLabel("\(latest.hexagons) new hexagons today\(newestPlace.map { ", in \($0)" } ?? "")")
            }

            EnamelPlate {
                if !summary.hasWalked {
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
                            Text(Figures.area(squareMetres: summary.squareMetres).value)
                                .font(ReachFont.display(direction, size: 62))
                                .foregroundStyle(palette.inkOnSurface)
                                .lineLimit(1)
                                .fixedSize()
                                .heroNumeral()
                            Text(Figures.area(squareMetres: summary.squareMetres).symbol)
                                .font(ReachFont.display(direction, size: 22, relativeTo: .title2))
                                .foregroundStyle(palette.inkOnSurface.opacity(0.85))
                                .lineLimit(1)
                                .fixedSize()
                        }
                        Text(hexagonLine)
                            .font(ReachFont.label(direction, size: 11))
                            .tracking(1.1)
                            .foregroundStyle(palette.inkOnSurfaceDim)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(.top, 4)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(summary.hasWalked
                ? "\(Figures.area(squareMetres: summary.squareMetres).value) square \(Units.system() == .imperial ? "miles" : "kilometres") explored, \(Figures.count(summary.hexagons)) hexagons\(cityShare.map { ", \($0) percent of New York" } ?? "")"
                : "Nothing painted yet. Walk out the door and the map fills in behind you.")
        }
    }

    // MARK: What the readout says

    /// "1,208 HEXAGONS · 0.35% OF NEW YORK". The share is left off when
    /// there is no geography to measure it against — never guessed.
    private var hexagonLine: String {
        let hexagons = "\(Figures.count(summary.hexagons)) HEXAGONS"
        guard let share = cityShare else { return hexagons }
        return "\(hexagons) · \(share)% OF NEW YORK"
    }

    private var cityShare: String? {
        guard let progress, progress.cityHexagonTotal > 0, progress.cityFraction > 0 else { return nil }
        return Figures.percent(progress.cityFraction)
    }

    /// The neighbourhood the most recent new ground is in. Taken from the
    /// borough figures rather than from a fresh lookup, so the plate and
    /// the borough page can never disagree.
    private var newestPlace: String? {
        guard let progress else { return nil }
        let places = progress.boroughs
            .flatMap(\.everywhere)
            .filter { $0.hexagonsOnLastWalk > 0 }
        guard let best = places.max(by: { $0.hexagonsOnLastWalk < $1.hexagonsOnLastWalk }) else { return nil }
        return best.name
    }

    private func newTodayLine(_ hexagons: Int) -> String {
        guard let place = newestPlace else { return "NEW TODAY · \(Figures.count(hexagons))" }
        return "NEW TODAY · \(Figures.count(hexagons)) · \(place.uppercased())"
    }
}

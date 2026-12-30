import ReachCore
import SwiftUI

private let palette = Palette.enamel
private let direction = DesignDirection.enamel

// MARK: You

/// What you have done, all of it, and the one thing worth showing anyone
/// else.
///
/// The brief's rule for the shareable image is that it shows shapes and
/// totals, never streets, never home, never a recent route — so the card
/// is totals and nothing else, with no geometry in it at all. There is
/// nothing in it to locate anybody with.
struct EnamelYouScreen: View {
    @Binding var section: EnamelSection
    let summary: ExploredSummary
    /// Opens Settings. The rail has two stops and Settings is not one of
    /// them: it belongs behind the page about you.
    var openSettings: (() -> Void)?
    /// Where you have been, against the city's own boundaries.
    var progress: MapProgress?
    /// Tapping a borough opens its page.
    var openBorough: ((String) -> Void)?
    /// Opens the gap questions. Quiet: it is a line on this page and
    /// nothing anywhere else — no notification, no prompt, no badge.
    var openFixGaps: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var valueColumn: CGFloat = 96
    @State private var cardImage: Image?

    private var hasWalked: Bool { summary.hasWalked }

    var body: some View {
        ScrollViewReader { scroller in
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                card
                if hasWalked {
                    shareRow
                    boroughs
                    table
                    streetNames
                }  else {
                    invitation
                }
                if hasWalked { fixGapsPlate }
                settingsPlate
                Color.clear.frame(height: 1).id("bottom")
            }
            .padding(.bottom, 28)
        }
        .background(palette.canvas)
        #if DEBUG
        // Lets a screenshot taken without a Simulator to swipe reach the
        // plates at the foot of the page.
        .task {
            guard UserDefaults.standard.bool(forKey: "youAtBottom") else { return }
            try? await Task.sleep(for: .seconds(1))
            scroller.scrollTo("bottom", anchor: .bottom)
        }
        #endif
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                EnamelRail(section: $section)
            }
            .padding(.horizontal, 16)
            // The fade is as tall as this padding, so the buttons
            // themselves always sit on solid colour. With less, a line of
            // type shows through them — on the You page it was the first
            // walk's date reading through MAP.
            .padding(.top, 24)
            .padding(.bottom, 8)
            // The page scrolls under the rail, so the rail needs
            // something solid behind it. A gradient that is still only
            // half opaque where the buttons sit lets a line of type read
            // through them — on the You page it was the first walk's date
            // showing through MAP — so the fade is short and everything
            // below it is the page's own colour.
            .background {
                VStack(spacing: 0) {
                    LinearGradient(colors: [palette.canvas.opacity(0), palette.canvas],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 24)
                    palette.canvas
                }
                .ignoresSafeArea()
            }
        }
        .task(id: summary) { cardImage = rendered() }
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

    /// What the map has opened, which is the figure every percentage on
    /// every screen is built from. The stored hexagons are still how the
    /// app counts underneath, but they measure a different, coarser thing
    /// — one hexagon is painted the moment a walk clips its corner — so
    /// showing both side by side would be showing two answers.
    private var groundOpened: Double {
        progress?.openedSquareMetres ?? summary.squareMetres
    }

    /// The thing you would show someone: how much ground, how many days,
    /// and nothing that says where any of it was.
    ///
    /// It had five borough bars when it was drawn against generated data.
    /// They are gone, because every one of them rested on
    /// a guess at which borough a hexagon sits in, and a
    /// guess is not something to put on somebody's own card. Stage 3's
    /// real boundaries bring them back.
    private var card: some View {
        EnamelPlate(corner: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text("REACH · NEW YORK")
                    .font(ReachFont.label(direction, size: 11))
                    .tracking(2.0)
                    .foregroundStyle(palette.inkOnSurfaceDim)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Figures.area(squareMetres: groundOpened).value)
                        .font(ReachFont.display(direction, size: 66))
                        .foregroundStyle(palette.inkOnSurface)
                        .lineLimit(1)
                        .fixedSize()
                        .heroNumeral()
                    Text(Figures.area(squareMetres: groundOpened).symbol)
                        .font(ReachFont.display(direction, size: 22, relativeTo: .title2))
                        .foregroundStyle(palette.inkOnSurface.opacity(0.85))
                        .fixedSize()
                }
                .padding(.top, 2)
                Text(cardHexagonLine)
                    .font(ReachFont.label(direction, size: 11))
                    .tracking(1.3)
                    .foregroundStyle(palette.inkOnSurfaceDim)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

                if let first = progress?.firstDay ?? summary.firstDay {
                    Text("SINCE \(first.formatted(.dateTime.month(.abbreviated).year()).uppercased())")
                        .font(ReachFont.label(direction, size: 11))
                        .tracking(1.3)
                        .foregroundStyle(palette.inkOnSurfaceDim)
                        .padding(.top, 14)
                }
                HStack(spacing: 18) {
                    cardFigure(Figures.count(progress?.daysWithNewGround
                                             ?? summary.daysWithNewGround),
                               "DAYS OF NEW GROUND")
                    if let best = progress?.bestDay {
                        cardFigure(Figures.ground(squareMetres: best.squareMetres), "BEST DAY")
                    }
                }
                .padding(.top, 10)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(Figures.area(squareMetres: groundOpened).value) square "
                            + "\(Units.system() == .imperial ? "miles" : "kilometres") walked")
    }

    /// "1,208 HEXAGONS WALKED · 0.35% OF NEW YORK", with the share left
    /// off when there is nothing real to measure it against.
    /// Hexagons are how the app counts, not something to read about: the
    /// card says what share of the city this is, which is the thing a
    /// number of hexagons was always standing in for.
    private var cardHexagonLine: String {
        guard let progress, progress.openableSquareMetres > 0, progress.fraction > 0 else {
            return "GROUND WALKED"
        }
        return "\(Figures.percent(progress.fraction))% OF NEW YORK WALKED"
    }

    private func cardFigure(_ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(ReachFont.display(direction, size: 26, relativeTo: .title2))
                .foregroundStyle(palette.inkOnSurface)
                .monospacedDigit()
            Text(caption)
                .font(ReachFont.label(direction, size: 9))
                .tracking(1.1)
                .foregroundStyle(palette.inkOnSurfaceDim)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(caption.lowercased()): \(value)")
    }

    @ViewBuilder
    private var shareRow: some View {
        // The picture handed over is this card and nothing else: totals,
        // no geometry, so it cannot show a street, a route or where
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

    // MARK: Boroughs

    /// One bar per borough, the whole city on one screen. A bar is a share
    /// of a real borough: the hexagons walked inside the city's own
    /// boundary, over every hexagon inside it once airports and cemeteries
    /// are left out.
    @ViewBuilder
    private var boroughs: some View {
        if let progress {
            VStack(spacing: 0) {
                heading("BOROUGHS")
                ForEach(progress.boroughs) { borough in
                    Button { openBorough?(borough.id) } label: { bar(for: borough) }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(borough.openedSquareMetres > 0
                            ? "\(borough.name), \(Figures.percent(borough.fraction)) percent "
                              + "of its streets walked"
                            : "\(borough.name), not walked yet")
                        .accessibilityHint("Opens the borough page")
                    Rectangle().fill(palette.hairline).frame(height: 0.5)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 24)
        }
    }

    private func bar(for borough: MapProgress.Borough) -> some View {
        let walked = borough.openedSquareMetres > 0
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(borough.name)
                    .font(ReachFont.body(16))
                    .foregroundStyle(walked ? palette.ink : palette.inkDim)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 8)
                Text(walked ? "\(Figures.percent(borough.fraction))%" : "not yet")
                    .font(walked ? ReachFont.display(direction, size: 16, relativeTo: .body)
                                 : ReachFont.body(13))
                    .foregroundStyle(walked ? palette.signature : palette.inkDim)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            // The bar itself. A borough you have barely started is a thin
            // sliver, not nothing: the point of the page is that early
            // progress is visible.
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Rectangle().fill(palette.hairline)
                    if walked {
                        Rectangle()
                            .fill(BoroughColor.color(for: borough.id))
                            .frame(width: max(2, proxy.size.width * borough.fraction))
                    }
                }
            }
            .frame(height: 7)
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    // MARK: All time

    private var table: some View {
        VStack(spacing: 0) {
            heading("ALL TIME")
            row("First walk", (progress?.firstDay ?? summary.firstDay).map {
                $0.formatted(.dateTime.month(.abbreviated).day().year())
            } ?? "—", numeric: false)
            row("Days with new ground",
                Figures.count(progress?.daysWithNewGround ?? summary.daysWithNewGround))
            row("Best day",
                progress?.bestDay.map { Figures.ground(squareMetres: $0.squareMetres) } ?? "—",
                note: progress?.bestDay.map {
                    $0.date.formatted(.dateTime.month(.abbreviated).day())
                },
                numeric: false)
            if let progress, progress.openableSquareMetres > 0 {
                row("Share of New York", "\(Figures.percent(progress.fraction))%")
                // Ground that belongs to no neighbourhood — bridges,
                // piers, the odd sliver the shoreline cut off. It is in
                // your total and in no percentage, and saying so is
                // better than letting the numbers quietly disagree.
                let outside = progress.openedSquareMetres - progress.cityOpenedSquareMetres
                if outside > 1_000 {
                    let area = Figures.area(squareMetres: outside)
                    row("Bridges and the water's edge",
                        "\(area.value) \(area.symbol.lowercased())",
                        note: "in no borough", numeric: false)
                }
            }
            row("Ground covered", Figures.ground(squareMetres: groundOpened),
                numeric: false)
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

    /// The quiet door to the gap questions.
    private var fixGapsPlate: some View {
        Button {
            openFixGaps?()
        } label: {
            EnamelPlate {
                HStack {
                    Text("FIX GAPS")
                        .font(ReachFont.label(direction, size: 13))
                        .tracking(2.0)
                        .foregroundStyle(palette.inkOnSurface)
                    Spacer()
                    Text("ROUTES ACROSS OLD GAPS")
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
        .accessibilityLabel("Fix gaps. Routes across old gaps")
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

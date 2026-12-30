import MapKit
import ReachCore
import SwiftUI

private let palette = Palette.enamel
private let direction = DesignDirection.enamel

/// Asking about the holes in old walks.
///
/// Guessing a route and drawing it is switched off, and stays off: on
/// fresh ground it was right 92.7% of the time, and a street painted
/// wrongly is a claim about somebody's life. Asking is a different thing
/// altogether. The guesser is allowed to be unsure here, because the
/// person who walked there is the one who answers, and nothing is drawn or
/// counted until they do.
///
/// Quiet by design: no notification, no prompt, no badge. It sits in the
/// page about you and waits to be opened.
@MainActor
@Observable
final class FixGapsModel {
    var walks: [GapKeeper.Walk] = []
    var offers: [String: SnapEngine.Offer] = [:]
    var loading = false
    /// Which of a gap's offered routes is on screen.
    var showing: [String: Int] = [:]
    var answered = 0

    private let gaps: GapKeeper

    init(gaps: GapKeeper) {
        self.gaps = gaps
    }

    func load() async {
        loading = true
        defer { loading = false }
        walks = gaps.walksToFix()
        let pending = walks.flatMap { walk in
            walk.questions.map { (id: $0.id, gap: $0.gap, witness: $0.witness) }
        }
        guard !pending.isEmpty else { return }
        // The rides the judge found, so that nothing is offered across one.
        // Core Motion cannot be trusted to rule a train out on its own: it
        // reports stationary or walking underground, which is exactly how
        // the subway went unnoticed for so long.
        let rides = ridesNow()
        let found = await Task.detached { SnapEngine.offers(for: pending, rides: rides) }.value
        offers = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func ridesNow() -> [TravelJudge.Stretch] {
        let (samples, spells) = gaps.samplesAndSpells()
        guard !samples.isEmpty else { return [] }
        return TravelJudge().judge(samples, spells: spells).filter { $0.travel == .riding }
    }

    func offer(for question: GapKeeper.Question) -> SnapEngine.Offer? {
        offers[question.id]
    }

    func shownRoute(for question: GapKeeper.Question) -> Int {
        showing[question.id] ?? 0
    }

    func showAnother(_ question: GapKeeper.Question) {
        guard let offer = offer(for: question), !offer.routes.isEmpty else { return }
        showing[question.id] = (shownRoute(for: question) + 1) % offer.routes.count
    }

    func yes(_ question: GapKeeper.Question) {
        guard let offer = offer(for: question) else { return }
        let index = shownRoute(for: question)
        guard index < offer.routes.count else { return }
        gaps.keepYourAnswer(id: question.id, route: offer.routes[index],
                            shape: offer.shapes[index], metres: offer.lengths[index],
                            runs: offer.runs[index], drawn: false)
        answered += 1
    }

    func keep(drawn: (route: [Int32], shape: [GeoCoordinate], metres: Double,
                      runs: [SnapEngine.StoredRun]),
              for question: GapKeeper.Question) {
        gaps.keepYourAnswer(id: question.id, route: drawn.route, shape: drawn.shape,
                            metres: drawn.metres, runs: drawn.runs, drawn: true)
        answered += 1
    }

    func no(_ question: GapKeeper.Question) {
        gaps.keepNo(id: question.id)
        answered += 1
    }

    func notNow(_ question: GapKeeper.Question) {
        gaps.keepNotNow(id: question.id)
    }

    func undo(_ record: GapRecord) {
        gaps.undo(id: record.id)
        answered = max(0, answered - 1)
    }

    func yourAnswers() -> [GapRecord] { gaps.yourAnswers() }
    var yourMetres: Double { gaps.yourMetres }
}

// MARK: - The screen

struct EnamelFixGapsScreen: View {
    @State var model: FixGapsModel
    var close: () -> Void

    /// Debug only: opens the first walk on launch, so a picture can be
    /// taken of the question itself without a Simulator to tap in.
    @State private var opened: [Int] = []

    var body: some View {
        NavigationStack(path: $opened) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    preamble
                    if model.loading {
                        waiting
                    } else if model.walks.isEmpty {
                        nothingToFix
                    } else {
                        ForEach(Array(model.walks.enumerated()), id: \.element.id) {
                            index, walk in
                            NavigationLink(value: index) {
                                walkPlate(walk)
                            }
                            .buttonStyle(SignPress())
                        }
                    }
                    yoursSoFar
                }
                .padding(.bottom, 32)
            }
            .background(palette.canvas)
            .navigationDestination(for: Int.self) { index in
                if index < model.walks.count {
                    FixOneWalkView(walk: model.walks[index], model: model)
                }
            }
            .navigationTitle("Fix gaps")
            .navigationBarTitleDisplayMode(.inline)
            #if DEBUG
            .task(id: model.walks.count) {
                guard UserDefaults.standard.bool(forKey: "openFirstGap"),
                      !model.walks.isEmpty, opened.isEmpty else { return }
                try? await Task.sleep(for: .seconds(1))
                opened = [0]
            }
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: close)
                }
            }
        }
        .task { await model.load() }
    }

    private var preamble: some View {
        Text("Where recording stopped for a while, Reach can offer the routes "
             + "that fit. Nothing is drawn or counted until you say so.")
            .font(ReachFont.body(14))
            .foregroundStyle(palette.inkDim)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 18)
    }

    private var waiting: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text("Looking at the gaps")
                .font(ReachFont.body(14))
                .foregroundStyle(palette.inkDim)
        }
        .padding(.horizontal, 20)
    }

    private var nothingToFix: some View {
        EnamelPlate {
            Text("No gaps waiting. Walks with holes in them will appear here.")
                .font(ReachFont.body(14))
                .foregroundStyle(palette.inkOnSurfaceDim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(18)
        }
        .padding(.horizontal, 16)
    }

    private func walkPlate(_ walk: GapKeeper.Walk) -> some View {
        EnamelPlate {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(walk.start.formatted(date: .abbreviated, time: .shortened))
                        .font(ReachFont.label(direction, size: 12))
                        .tracking(1.4)
                        .foregroundStyle(palette.inkOnSurface)
                    Text("\(walk.questions.count) gap"
                         + (walk.questions.count == 1 ? "" : "s"))
                        .font(ReachFont.body(13))
                        .foregroundStyle(palette.inkOnSurfaceDim)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .foregroundStyle(palette.inkOnSurfaceDim)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
        }
        .modifier(SinkOnPress())
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var yoursSoFar: some View {
        let yours = model.yourAnswers()
        if !yours.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("ADDED BY YOU")
                    .font(ReachFont.label(direction, size: 11))
                    .tracking(2.0)
                    .foregroundStyle(palette.inkDim)
                    .padding(.horizontal, 20)
                ForEach(yours, id: \.id) { record in
                    EnamelPlate {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(record.start.formatted(date: .abbreviated,
                                                            time: .shortened))
                                    .font(ReachFont.body(13))
                                    .foregroundStyle(palette.inkOnSurface)
                                Text(Figures.distance(metres: record.metres ?? 0)
                                     + (record.drawnByHand ? " · you drew it"
                                                           : " · you confirmed it"))
                                    .font(ReachFont.body(12))
                                    .foregroundStyle(palette.inkOnSurfaceDim)
                            }
                            Spacer()
                            Button("Undo") { model.undo(record) }
                                .font(ReachFont.label(direction, size: 11))
                                .tracking(1.2)
                                .foregroundStyle(palette.signature)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.top, 28)
        }
    }
}

// MARK: - One walk, one question at a time

/// A long walk with four holes in it is one conversation, not four.
struct FixOneWalkView: View {
    let walk: GapKeeper.Walk
    @State var model: FixGapsModel
    @State private var at = 0
    @State private var drawing = false
    @State private var taps: [GeoCoordinate] = []
    @State private var drawn: (route: [Int32], shape: [GeoCoordinate], metres: Double,
                               runs: [SnapEngine.StoredRun])?
    @State private var streets: [[GeoCoordinate]] = []
    @State private var snapping = false
    @Environment(\.dismiss) private var dismiss

    private var question: GapKeeper.Question? {
        at < walk.questions.count ? walk.questions[at] : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if let question {
                counter
                map(for: question)
                details(for: question)
                Spacer(minLength: 0)
                if drawing {
                    drawingButtons(for: question)
                } else {
                    answerButtons(for: question)
                }
            } else {
                finished
            }
        }
        .background(palette.canvas)
        #if DEBUG
        // Debug only: so a picture can be taken of the drawing step without
        // a Simulator to tap in.
        .task {
            guard UserDefaults.standard.bool(forKey: "openDrawing"),
                  let question = walk.questions.first else { return }
            try? await Task.sleep(for: .seconds(1))
            startDrawing(question)
        }
        #endif
        .navigationTitle(drawing ? "Draw it yourself" : "Did you walk this way?")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var counter: some View {
        Text("GAP \(at + 1) OF \(walk.questions.count)")
            .font(ReachFont.label(direction, size: 11))
            .tracking(2.0)
            .foregroundStyle(palette.inkDim)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 10)
    }

    private func map(for question: GapKeeper.Question) -> some View {
        GapMapView(from: question.from, to: question.to,
                   suggestion: drawing ? (drawn?.shape ?? []) : shownShape(for: question),
                   streets: drawing ? streets : [],
                   taps: taps,
                   onTap: drawing ? { place in
                       taps.append(place)
                       Task { await snap() }
                   } : nil)
            .frame(height: 320)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 16)
    }

    private func shownShape(for question: GapKeeper.Question) -> [GeoCoordinate] {
        guard let offer = model.offer(for: question) else { return [] }
        let index = model.shownRoute(for: question)
        guard index < offer.shapes.count else { return [] }
        return offer.shapes[index]
    }

    @ViewBuilder
    private func details(for question: GapKeeper.Question) -> some View {
        let offer = model.offer(for: question)
        VStack(alignment: .leading, spacing: 6) {
            Text(question.start.formatted(date: .abbreviated, time: .shortened)
                 + " · " + gapLength(question))
                .font(ReachFont.body(13))
                .foregroundStyle(palette.inkDim)
            if drawing {
                Text(drawn.map { "Your line follows "
                        + Figures.distance(metres: $0.metres) + " of street." }
                     ?? "Tap along the streets you walked. The line snaps to them.")
                    .font(ReachFont.body(14))
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let offer, !offer.routes.isEmpty {
                let index = model.shownRoute(for: question)
                Text("Route \(index + 1) of \(offer.routes.count) · "
                     + Figures.distance(metres: offer.lengths[index]))
                    .font(ReachFont.body(14))
                    .foregroundStyle(palette.ink)
                Text(offer.reason)
                    .font(ReachFont.body(12))
                    .foregroundStyle(palette.inkDim)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("No route to suggest here.")
                    .font(ReachFont.body(14))
                    .foregroundStyle(palette.ink)
                Text(offer?.reason ?? "nothing was kept about this time")
                    .font(ReachFont.body(12))
                    .foregroundStyle(palette.inkDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 14)
    }

    private func gapLength(_ question: GapKeeper.Question) -> String {
        let minutes = Int((question.end.timeIntervalSince(question.start) / 60).rounded())
        return "\(minutes) min with nothing recorded"
    }

    // MARK: The answers

    @ViewBuilder
    private func answerButtons(for question: GapKeeper.Question) -> some View {
        let offer = model.offer(for: question)
        let hasRoutes = !(offer?.routes.isEmpty ?? true)
        VStack(spacing: 8) {
            if hasRoutes {
                signButton("YES, I WALKED THIS", strong: true) {
                    model.yes(question)
                    next()
                }
                if (offer?.routes.count ?? 0) > 1 {
                    signButton("ANOTHER ROUTE") { model.showAnother(question) }
                }
            }
            if offer?.mayDraw ?? true {
                signButton("DRAW IT MYSELF") { startDrawing(question) }
            }
            HStack(spacing: 8) {
                signButton("NO") {
                    model.no(question)
                    next()
                }
                signButton("NOT NOW") {
                    model.notNow(question)
                    next()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    @ViewBuilder
    private func drawingButtons(for question: GapKeeper.Question) -> some View {
        VStack(spacing: 8) {
            signButton(snapping ? "SNAPPING…" : "KEEP THIS LINE", strong: true) {
                guard let drawn else { return }
                model.keep(drawn: drawn, for: question)
                stopDrawing()
                next()
            }
            .disabled(drawn == nil || snapping)
            .opacity(drawn == nil ? 0.45 : 1)
            HStack(spacing: 8) {
                signButton("START AGAIN") {
                    taps = []
                    drawn = nil
                }
                signButton("CANCEL") { stopDrawing() }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    private func signButton(_ title: String, strong: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            EnamelPlate {
                Text(title)
                    .font(ReachFont.label(direction, size: 12))
                    .tracking(1.6)
                    // `signature` is the plate's own green, so a strong
                    // label written in it disappeared into the sign: the
                    // YES button read as an empty plate. The accent yellow
                    // is what carries emphasis everywhere else here.
                    .foregroundStyle(strong ? palette.support : palette.inkOnSurface)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .modifier(SinkOnPress())
        }
        .buttonStyle(SignPress())
    }

    private var finished: some View {
        VStack(spacing: 14) {
            Spacer()
            Text("That's this walk done.")
                .font(ReachFont.body(16))
                .foregroundStyle(palette.ink)
            signButton("BACK TO THE LIST") { dismiss() }
                .padding(.horizontal, 16)
            Spacer()
        }
    }

    private func next() {
        drawn = nil
        taps = []
        at += 1
    }

    private func startDrawing(_ question: GapKeeper.Question) {
        drawing = true
        taps = []
        drawn = nil
        let middle = GeoCoordinate(
            latitude: (question.from.latitude + question.to.latitude) / 2,
            longitude: (question.from.longitude + question.to.longitude) / 2)
        let reach = max(400, Geo.distance(question.from, question.to))
        Task {
            streets = await Task.detached {
                SnapEngine.streetsAround(middle, radius: reach)
            }.value
        }
    }

    private func stopDrawing() {
        drawing = false
        streets = []
        taps = []
        drawn = nil
    }

    private func snap() async {
        guard taps.count >= 2 else { return }
        snapping = true
        defer { snapping = false }
        let points = taps
        drawn = await Task.detached { SnapEngine.drawn(through: points) }.value
    }
}

// MARK: - The little map a question is asked on

/// A suggestion is drawn as a dotted line, and nothing else on this map is
/// dotted. Walked streets are solid and lit; a dotted line has never been
/// used for anything in Reach, so it cannot be mistaken for ground that
/// was recorded. It is also the convention a map reader already knows: a
/// dotted line is a way that might be taken, not one that was.
struct GapMapView: UIViewRepresentable {
    let from: GeoCoordinate
    let to: GeoCoordinate
    /// The route being offered, or the line being drawn.
    var suggestion: [GeoCoordinate] = []
    /// Streets to show faintly while drawing, so there is something to aim at.
    var streets: [[GeoCoordinate]] = []
    /// Where the finger has been.
    var taps: [GeoCoordinate] = []
    /// Nil outside drawing mode, which also turns the tap handler off.
    var onTap: ((GeoCoordinate) -> Void)?

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat,
                                                       emphasisStyle: .muted)
        configuration.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = configuration
        map.showsCompass = false
        map.showsScale = false
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.setRegion(region, animated: false)
        let tap = UITapGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.tapped(_:)))
        map.addGestureRecognizer(tap)
        context.coordinator.map = map
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.onTap = onTap
        map.removeOverlays(map.overlays)
        map.removeAnnotations(map.annotations)
        for street in streets where street.count > 1 {
            map.addOverlay(line(street, kind: .street), level: .aboveRoads)
        }
        if suggestion.count > 1 {
            map.addOverlay(line(suggestion, kind: onTap == nil ? .suggestion : .drawn),
                           level: .aboveLabels)
        }
        for (index, place) in [from, to].enumerated() {
            let pin = MKPointAnnotation()
            pin.coordinate = CLLocationCoordinate2D(latitude: place.latitude,
                                                    longitude: place.longitude)
            pin.title = index == 0 ? "Last seen here" : "Seen again here"
            map.addAnnotation(pin)
        }
        for place in taps {
            let pin = TapPin()
            pin.coordinate = CLLocationCoordinate2D(latitude: place.latitude,
                                                    longitude: place.longitude)
            map.addAnnotation(pin)
        }
    }

    private enum Kind { case suggestion, drawn, street }

    private func line(_ points: [GeoCoordinate], kind: Kind) -> KindedPolyline {
        let coordinates = points.map {
            CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
        }
        let polyline = KindedPolyline(coordinates: coordinates, count: coordinates.count)
        polyline.dotted = kind != .street
        polyline.faint = kind == .street
        polyline.mine = kind == .drawn
        return polyline
    }

    /// Both ends of the gap, with room around them.
    private var region: MKCoordinateRegion {
        let midLat = (from.latitude + to.latitude) / 2
        let midLon = (from.longitude + to.longitude) / 2
        let spanLat = max(abs(from.latitude - to.latitude) * 2.4, 0.006)
        let spanLon = max(abs(from.longitude - to.longitude) * 2.4, 0.006)
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: midLat, longitude: midLon),
            span: MKCoordinateSpan(latitudeDelta: spanLat, longitudeDelta: spanLon))
    }

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap) }

    final class KindedPolyline: MKPolyline {
        var dotted = true
        var faint = false
        var mine = false
    }

    final class TapPin: MKPointAnnotation {}

    final class Coordinator: NSObject, MKMapViewDelegate {
        var onTap: ((GeoCoordinate) -> Void)?
        weak var map: MKMapView?

        init(onTap: ((GeoCoordinate) -> Void)?) {
            self.onTap = onTap
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let onTap, let map else { return }
            let point = gesture.location(in: map)
            let where_ = map.convert(point, toCoordinateFrom: map)
            onTap(GeoCoordinate(latitude: where_.latitude, longitude: where_.longitude))
        }

        func mapView(_ mapView: MKMapView,
                     rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let polyline = overlay as? KindedPolyline else {
                return MKOverlayRenderer(overlay: overlay)
            }
            let renderer = MKPolylineRenderer(polyline: polyline)
            if polyline.faint {
                renderer.strokeColor = UIColor.systemGray.withAlphaComponent(0.35)
                renderer.lineWidth = 6
            } else {
                renderer.strokeColor = polyline.mine
                    ? UIColor(palette.support) : UIColor(palette.signature)
                // Thinner than a walked street and plainly dashed. Five
                // points with round caps and a two-point dash drew a row of
                // fat blobs that read as paint rather than as a question.
                renderer.lineWidth = 3.5
                renderer.lineDashPattern = [7, 7]
                renderer.lineCap = .butt
            }
            return renderer
        }

        func mapView(_ mapView: MKMapView,
                     viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            let isTap = annotation is TapPin
            let id = isTap ? "tap" : "end"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                ?? MKAnnotationView(annotation: annotation, reuseIdentifier: id)
            view.annotation = annotation
            let size: CGFloat = isTap ? 10 : 14
            let dot = UIView(frame: CGRect(x: 0, y: 0, width: size, height: size))
            dot.backgroundColor = isTap ? UIColor(palette.support) : UIColor(palette.ink)
            dot.layer.cornerRadius = size / 2
            dot.layer.borderWidth = 2
            dot.layer.borderColor = UIColor.white.cgColor
            view.frame = dot.frame
            view.subviews.forEach { $0.removeFromSuperview() }
            view.addSubview(dot)
            view.canShowCallout = !isTap
            return view
        }
    }
}

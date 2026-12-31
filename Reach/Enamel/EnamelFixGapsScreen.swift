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
    /// Bumped whenever an answer is given or taken back.
    ///
    /// The two lists below are read out of SwiftData rather than held here,
    /// so nothing about them is observable: taking back the only answer
    /// there was left `answered` at zero, nothing changed as far as SwiftUI
    /// could see, and the row stayed on screen with its Undo button.
    var revision = 0

    let gaps: GapKeeper

    init(gaps: GapKeeper) {
        self.gaps = gaps
    }

    /// Reads the gaps, works out what to offer, and puts it on screen.
    ///
    /// Everything slow happens off the main thread. What stays here is the
    /// fetching, because SwiftData lives here, and only bytes and plain
    /// values cross over: decoding a window of fixes per gap, finding the
    /// gap in it, judging the rides around it and searching the street
    /// network for routes all happen elsewhere. Done on this thread — as it
    /// was — opening the screen decoded days of fixes and judged the whole
    /// of them where the map is drawn.
    func load() async {
        loading = true
        defer { loading = false }
        let evidence = gaps.evidenceForQuestions()
        let found = await Task.detached {
            // The rides the judge found, so that nothing is offered across
            // one. Core Motion cannot be trusted to rule a train out on its
            // own: it reports stationary or walking underground, which is
            // exactly how the subway went unnoticed for so long. The judge
            // is given the step counts too, so it finds the same rides here
            // that the map found.
            let (walks, rides) = GapKeeper.askable(from: evidence)
            let pending = walks.flatMap { walk in
                walk.questions.map { (id: $0.id, gap: $0.gap, witness: $0.witness) }
            }
            guard !pending.isEmpty else { return (walks, [SnapEngine.Offer]()) }
            return (walks, SnapEngine.offers(for: pending, rides: rides))
        }.value
        walks = found.0
        offers = Dictionary(found.1.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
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
        revision += 1
    }

    func keep(drawn: SnapEngine.Drawing, for question: GapKeeper.Question) {
        guard drawn.isLine else { return }
        gaps.keepYourAnswer(id: question.id, route: drawn.route, shape: drawn.shape,
                            metres: drawn.metres, runs: drawn.runs, drawn: true)
        answered += 1
        revision += 1
    }

    func no(_ question: GapKeeper.Question) {
        gaps.keepNo(id: question.id)
        answered += 1
        revision += 1
    }

    func notNow(_ question: GapKeeper.Question) {
        gaps.keepNotNow(id: question.id)
        revision += 1
    }

    /// Takes an answer back — a confirmed route or a "no" alike — and asks
    /// the question again.
    ///
    /// Reloading is the point: the gap is waiting again, so it belongs back
    /// in the list of walks to fix, and leaving the list as it was would
    /// mean the undo appeared to do nothing until the screen was closed and
    /// opened.
    func undo(_ record: GapRecord) {
        gaps.undo(id: record.id)
        answered = max(0, answered - 1)
        revision += 1
        Task { await load() }
    }

    /// How many of a walk's gaps are still unanswered.
    ///
    /// Read through `revision` so the list moves when an answer is given.
    /// Without it a walk that had just been confirmed stayed in the list of
    /// walks to fix while also appearing under ADDED BY YOU, which reads as
    /// the answer not having been taken.
    func stillWaiting(in walk: GapKeeper.Walk) -> Int {
        _ = revision
        let open = gaps.openQuestions()
        return walk.questions.filter { open.contains($0.id) }.count
    }

    func yourAnswers() -> [GapRecord] { gaps.yourAnswers() }
    func notWalked() -> [GapRecord] { gaps.notWalked() }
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
                    } else if model.walks.allSatisfy({ model.stillWaiting(in: $0) == 0 }) {
                        nothingToFix
                    } else {
                        ForEach(Array(model.walks.enumerated()), id: \.element.id) {
                            index, walk in
                            // Answered walks drop out, while the numbering
                            // stays the same: what is pushed is an index
                            // into `walks`, so the list may hide a row but
                            // must not renumber the rest.
                            let left = model.stillWaiting(in: walk)
                            if left > 0 {
                                NavigationLink(value: index) {
                                    walkPlate(walk, left: left)
                                }
                                .buttonStyle(SignPress())
                            }
                        }
                    }
                    yoursSoFar
                    notWalked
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

    private func walkPlate(_ walk: GapKeeper.Walk, left: Int) -> some View {
        EnamelPlate {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(walk.start.formatted(date: .abbreviated, time: .shortened))
                        .font(ReachFont.label(direction, size: 12))
                        .tracking(1.4)
                        .foregroundStyle(palette.inkOnSurface)
                    Text("\(left) gap" + (left == 1 ? "" : "s"))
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
        // Read so that SwiftUI knows this list depends on it; the records
        // themselves come from SwiftData and are not observable here.
        let _ = model.revision
        let yours = model.yourAnswers()
        if !yours.isEmpty {
            answerList("ADDED BY YOU", yours) { record in
                Figures.distance(metres: record.metres ?? 0)
                    + (record.drawnByHand ? " · you drew it" : " · you confirmed it")
            }
        }
    }

    /// The gaps you said you did not walk.
    ///
    /// Kept in sight, and takeable back. "No" is an answer like any other
    /// and somebody who taps it by mistake — it sits next to NOT NOW —
    /// otherwise has no way of ever being asked again.
    @ViewBuilder
    private var notWalked: some View {
        let _ = model.revision
        let dismissed = model.notWalked()
        if !dismissed.isEmpty {
            answerList("NOT WALKED", dismissed) { _ in "you said you didn't walk it" }
        }
    }

    private func answerList(_ title: String, _ records: [GapRecord],
                            describe: @escaping (GapRecord) -> String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(ReachFont.label(direction, size: 11))
                .tracking(2.0)
                .foregroundStyle(palette.inkDim)
                .padding(.horizontal, 20)
            ForEach(records, id: \.id) { record in
                EnamelPlate {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(record.start.formatted(date: .abbreviated,
                                                        time: .shortened))
                                .font(ReachFont.body(13))
                                .foregroundStyle(palette.inkOnSurface)
                            Text(describe(record))
                                .font(ReachFont.body(12))
                                .foregroundStyle(palette.inkOnSurfaceDim)
                        }
                        Spacer()
                        Button("Undo") { model.undo(record) }
                            .font(ReachFont.label(direction, size: 11))
                            .tracking(1.2)
                            // Not `signature`, which is the plate's own
                            // green: an Undo written in it is an invisible
                            // button on a dark green row, which is the same
                            // fault the YES label had.
                            .foregroundStyle(palette.support)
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

// MARK: - One walk, one question at a time

/// A long walk with four holes in it is one conversation, not four.
struct FixOneWalkView: View {
    let walk: GapKeeper.Walk
    @State var model: FixGapsModel
    @State private var at = 0
    @State private var drawing = false
    @State private var taps: [GeoCoordinate] = []
    @State private var drawn: SnapEngine.Drawing?
    /// Which snap this is. A tap while the last one is still searching
    /// makes the answer it comes back with a line through corners that are
    /// no longer the corners tapped, so it is thrown away.
    @State private var snapNumber = 0
    @State private var streets: [[GeoCoordinate]] = []
    @State private var snapping = false
    @Environment(\.dismiss) private var dismiss

    /// The gaps of this walk that are still waiting on an answer.
    ///
    /// Worked out once, when the screen opens, and not again while it is
    /// open: answering one has to leave the others where they are, or the
    /// list would shuffle under the counter as you work down it. Coming
    /// back to a walk you half answered starts at the first gap you have
    /// not reached yet, instead of making you walk past the ones you have.
    @State private var asking: [GapKeeper.Question] = []

    private var question: GapKeeper.Question? {
        at < asking.count ? asking[at] : nil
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
        .task {
            guard asking.isEmpty else { return }
            asking = Self.stillToAsk(of: walk, open: model.gaps.openQuestions())
        }
        #if DEBUG
        // Debug only: so a picture can be taken of the drawing step without
        // a Simulator to tap in.
        .task {
            guard UserDefaults.standard.bool(forKey: "openDrawing"),
                  let question = asking.first ?? walk.questions.first else { return }
            try? await Task.sleep(for: .seconds(1))
            startDrawing(question)
        }
        #endif
        .navigationTitle(drawing ? "Draw it yourself" : "Did you walk this way?")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// The gaps of a walk that have not been answered yet.
    ///
    /// All of them if every one has been answered, so that arriving at a
    /// finished walk shows the walk rather than an empty screen.
    static func stillToAsk(of walk: GapKeeper.Walk,
                           open: Set<String>) -> [GapKeeper.Question] {
        let waiting = walk.questions.filter { open.contains($0.id) }
        return waiting.isEmpty ? walk.questions : waiting
    }

    private var counter: some View {
        Text("GAP \(at + 1) OF \(asking.count)")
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
            // A new map when the mode changes, rather than the same one
            // re-dressed. Switching to drawing left the offered route
            // dotted across the screen while somebody tapped their own
            // line over the top of it; tying the view's identity to the
            // mode means the overlays of one mode cannot outlive it.
            .id(drawing)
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
                Text(drawingSays)
                    .font(ReachFont.body(14))
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let trouble = drawn?.trouble {
                    Text(trouble)
                        .font(ReachFont.body(12))
                        .foregroundStyle(palette.support)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let offer, !offer.routes.isEmpty {
                let index = model.shownRoute(for: question)
                Text("Route \(index + 1) of \(offer.routes.count) · "
                     + Figures.distance(metres: offer.lengths[index]))
                    .font(ReachFont.body(14))
                    .foregroundStyle(palette.ink)
                Text(offer.reason
                     + (offer.pacedMetres.map {
                         " · " + Figures.distance(metres: $0) } ?? ""))
                    .font(ReachFont.body(12))
                    .foregroundStyle(palette.inkDim)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if offer?.mayDraw == false {
                    Text("Reach thinks this was a ride.")
                        .font(ReachFont.body(14))
                        .foregroundStyle(palette.support)
                    Text("No route is suggested across a ride, but you can "
                         + "still draw one if you walked it.")
                        .font(ReachFont.body(12))
                        .foregroundStyle(palette.inkDim)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("No route to suggest here.")
                        .font(ReachFont.body(14))
                        .foregroundStyle(palette.ink)
                }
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
            // Always offered, even where Reach believes this was a ride.
            // It is still only a belief, and the person was there: a gap
            // the judge reads as a train is sometimes the walk home from
            // the station with the phone in a pocket. What Reach will not
            // do is *suggest* a route across a ride, because a suggestion
            // it got wrong is one tap from being on the map.
            signButton("DRAW IT MYSELF") { startDrawing(question) }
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
                guard let drawn, drawn.isLine else { return }
                model.keep(drawn: drawn, for: question)
                stopDrawing()
                next()
            }
            .disabled(!(drawn?.isLine ?? false) || snapping)
            .opacity((drawn?.isLine ?? false) ? 1 : 0.45)
            HStack(spacing: 8) {
                signButton("UNDO LAST TAP") {
                    guard !taps.isEmpty else { return }
                    taps.removeLast()
                    drawn = nil
                    Task { await snap() }
                }
                .disabled(taps.isEmpty || snapping)
                .opacity(taps.isEmpty ? 0.45 : 1)
                signButton("START AGAIN") {
                    // The search in progress is cancelled with the taps.
                    // Without this the line came back: a snap still
                    // running answers with a route through corners that
                    // have just been cleared, and it lands a moment after
                    // the screen goes blank.
                    snapNumber += 1
                    snapping = false
                    taps = []
                    drawn = nil
                }
            }
            signButton("CANCEL") { stopDrawing() }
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
        // Cancels the search as well as the taps, so a snap still running
        // cannot hand back a line after the drawing has been put away.
        snapNumber += 1
        snapping = false
        drawing = false
        streets = []
        taps = []
        drawn = nil
    }

    /// Snaps the taps so far, and ignores an answer that has been overtaken.
    ///
    /// Searching the street network takes long enough for a second tap to
    /// arrive while the first search is running, and the two come back in
    /// whichever order they finish. The older answer is a line through
    /// corners that are no longer the corners tapped, and letting it land
    /// made the line jump back a tap.
    private func snap() async {
        guard !taps.isEmpty else {
            drawn = nil
            return
        }
        snapNumber += 1
        let mine = snapNumber
        snapping = true
        let points = taps
        let found = await Task.detached { SnapEngine.drawing(through: points) }.value
        guard mine == snapNumber else { return }
        snapping = false
        drawn = found
    }

    /// What to say while somebody is drawing.
    private var drawingSays: String {
        if let drawn, drawn.isLine {
            var said = "Your line follows " + Figures.distance(metres: drawn.metres)
                + " of street."
            if drawn.missed > 0 {
                said += drawn.missed == 1
                    ? " One tap wasn't on a street and was left out."
                    : " \(drawn.missed) taps weren't on streets and were left out."
            }
            return said
        }
        if taps.isEmpty {
            return "Tap the street corners you walked past, in order. "
                + "The line snaps to the streets between them."
        }
        if taps.count == 1 {
            return "One corner so far. Tap the next one."
        }
        return "Tap the street corners you walked past, in order."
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

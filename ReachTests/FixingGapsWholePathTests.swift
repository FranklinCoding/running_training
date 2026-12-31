import XCTest
import SwiftData
@testable import Reach
import ReachCore

/// Answering a gap, the whole way through.
///
/// The earlier tests measured the storing of an answer, which is only the
/// first half. An answer that is stored and counts for nothing is the one
/// thing this feature promises not to do, and that is exactly what it did:
/// the stretches were kept correctly and the only caller that would have
/// drawn them sat behind a switch that is permanently off. So this starts
/// where somebody taps YES and finishes at the figures on the map — the
/// ground opened, the distance walked, and the percentages — then takes the
/// answer back and watches them come down again.
final class FixingGapsWholePathTests: XCTestCase {
    private var network: StreetNetwork!
    private var engine: SnapEngine!
    private var cacheName = "T.bin"

    override func setUpWithError() throws {
        guard let loaded = CityNetwork.load() else {
            throw XCTSkip("the street network is not in this build")
        }
        network = loaded
        engine = SnapEngine()
        cacheName = "WholePath-\(UUID().uuidString).bin"
        SnapEngine.cameBack()
    }

    override func tearDown() {
        let file = URL.applicationSupportDirectory.appendingPathComponent(cacheName)
        try? FileManager.default.removeItem(at: file)
        super.tearDown()
    }

    /// The streets in a route, end to end, which is what a line drawn
    /// along it has to come to.
    private func streetMetres(_ route: [Int32]) -> Double {
        route.reduce(0.0) { $0 + Double(network.edges[Int($1)].length) }
    }

    @MainActor
    private func store() throws -> RecordingStore {
        let container = try ModelContainer(
            for: PointBatch.self, ExploredCell.self, RecorderLogEntry.self, GapRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        return RecordingStore(context: ModelContext(container))
    }

    /// A walk with a hole in the middle of it, written into the store, with
    /// the gap record iOS would have left behind.
    ///
    /// `daysAgo` is the whole point of one of these tests: the questions
    /// used to be rebuilt by re-finding the gaps in the last six and a half
    /// days of fixes, so a gap older than that vanished from the screen
    /// while its record sat on disk. Thirty days is well past anything Core
    /// Motion remembers and well inside what the record does.
    @MainActor
    private func walkWithAGap(in store: RecordingStore, daysAgo: Double,
                              metresApart: Double = 900, holeMetres: Double = 400)
        throws -> (id: String, metres: Double) {
        // A real walk along connected streets, from one point to another a
        // good way off. Walking whichever street comes next instead — which
        // is how the other fixtures here are built — wanders round a few
        // blocks and comes back, so the two ends of a four-hundred-metre
        // hole end up fifty metres apart and no route of the right length
        // exists to be offered. A gap worth asking about is one where
        // somebody actually went somewhere.
        let seed = GeoCoordinate(latitude: 40.6815, longitude: -73.9771)
        let far = GeoCoordinate(
            latitude: seed.latitude + metresApart / StreetNetwork.metresPerDegree,
            longitude: seed.longitude)
        let walk = try XCTUnwrap(RouteGuesser(network: network).draw(through: [seed, far]),
                                 "no walkable way between the two ends")
        let path = Scenarios.densify(walk.shape, everyMetres: 8)
        try XCTSkipIf(path.count < 8, "no long enough run near the seed")

        // Walked at an ordinary pace, with a hole in the middle of it.
        //
        // The hole has to be longer than `joinAcrossRestMetres`, or the
        // matcher bridges it by itself and there is nothing for an answer
        // to add: a short hole in one walk is already handled, and it is the
        // long ones that get asked about.
        var along = [0.0]
        for index in 1..<path.count {
            along.append(along[index - 1] + Geo.distance(path[index - 1], path[index]))
        }
        let total = along[along.count - 1]
        try XCTSkipIf(total < holeMetres * 2, "no long enough run near the seed")
        let from = (total - holeMetres) / 2
        let begins = Date(timeIntervalSinceNow: -daysAgo * 86_400).timeIntervalSince1970
        var time = begins
        var samples: [LocationSample] = []
        let first = try XCTUnwrap(along.firstIndex { $0 >= from })
        let last = try XCTUnwrap(along.lastIndex { $0 <= from + holeMetres })
        try XCTSkipIf(last <= first, "the hole fell outside the run")
        let hole = first...last
        // The silence lasts as long as walking the hole takes. Anything
        // else describes somebody who did not walk it: eighteen minutes to
        // cover four hundred metres is nobody's walking pace, and the
        // suggester is right to refuse every route for such a gap.
        let silence = (along[last] - along[first]) / 1.35
        var lastBefore = begins, firstAfter = begins
        var missing = 0.0
        for (index, point) in path.enumerated() {
            if index > 0 { time += Geo.distance(path[index - 1], point) / 1.35 }
            if hole.contains(index) {
                if index == hole.lowerBound { lastBefore = time }
                if index > hole.lowerBound {
                    missing += Geo.distance(path[index - 1], point)
                }
                continue
            }
            if index == hole.upperBound + 1 {
                // The silence: nothing recorded, and time passing.
                time = lastBefore + silence
                firstAfter = time
            }
            samples.append(LocationSample(timestamp: time,
                                          latitude: point.latitude,
                                          longitude: point.longitude,
                                          horizontalAccuracy: 9, speed: 1.35, course: -1))
        }
        try XCTSkipIf(missing < 60, "the hole is too small to ask about")
        for chunk in stride(from: 0, to: samples.count, by: 60) {
            let slice = Array(samples[chunk..<min(chunk + 60, samples.count)])
            store.context.insert(PointBatch(samples: slice))
        }

        // What Core Motion remembered about the silence, kept at the time.
        let witness = GapWitness(
            start: lastBefore, end: firstAfter,
            steps: Int(missing * 1.38), metres: missing,
            spells: [.init(kind: .walking, start: lastBefore,
                           seconds: firstAfter - lastBefore)])
        let id = "\(Int(lastBefore.rounded()))-\(Int(firstAfter.rounded()))"
        let record = GapRecord(id: id,
                               start: Date(timeIntervalSince1970: lastBefore),
                               end: Date(timeIntervalSince1970: firstAfter),
                               witness: try JSONEncoder().encode(witness))
        record.answered = true
        store.context.insert(record)
        _ = store.save()
        return (id, missing)
    }

    /// What the map shows, through the same door the app goes through.
    private func mapNow(_ store: RecordingStore,
                        answers: [MapMatcher.Run]) async throws -> SnappedWalking {
        let drawn = await engine.walking(
            for: "test", name: cacheName,
            mark: { await MainActor.run { SnappedStore.Fingerprint(batches: 1, firstFix: 0) } },
            fixes: { _ in await MainActor.run { (store.payloads(since: .distantPast).stored, []) } },
            guessed: { answers })
        return try XCTUnwrap(drawn, "the snapping engine produced nothing")
    }

    // MARK: A gap thirty days old

    /// The case the week-long window hid completely.
    @MainActor
    func testAGapThirtyDaysOldIsStillAskedAbout() async throws {
        let store = try store()
        let gaps = GapKeeper(store: store)
        let made = try walkWithAGap(in: store, daysAgo: 30)

        let evidence = gaps.evidenceForQuestions()
        XCTAssertEqual(evidence.count, 1,
                       "a thirty-day-old gap still has its fixes and its record")
        let (walks, rides) = GapKeeper.askable(from: evidence)
        XCTAssertEqual(walks.count, 1, "and is still a question")
        XCTAssertEqual(walks.first?.questions.first?.id, made.id)
        XCTAssertTrue(rides.isEmpty, "nothing here was a ride")

        // And it is offered routes, which is the other half of being asked.
        let pending = walks.flatMap { walk in
            walk.questions.map { (id: $0.id, gap: $0.gap, witness: $0.witness) }
        }
        let offers = SnapEngine.offers(for: pending, rides: rides)
        XCTAssertEqual(offers.count, 1)
        XCTAssertTrue(offers[0].mayDraw, "a walked gap may always be drawn by hand")
    }

    // MARK: Coming back to a walk you half answered

    /// Reopening a walk shows the gaps still waiting, not the ones done.
    @MainActor
    func testAPartlyAnsweredWalkOnlyAsksWhatIsLeft() throws {
        let questions = (1...4).map { number in
            GapKeeper.Question(
                id: "gap-\(number)",
                start: Date(timeIntervalSince1970: Double(number) * 600),
                end: Date(timeIntervalSince1970: Double(number) * 600 + 200),
                gap: Gap(before: LocationSample(timestamp: 0, latitude: 40.68,
                                                longitude: -73.97,
                                                horizontalAccuracy: 10, speed: -1, course: -1),
                         after: LocationSample(timestamp: 200, latitude: 40.681,
                                               longitude: -73.971,
                                               horizontalAccuracy: 10, speed: -1, course: -1)),
                witness: GapWitness(start: 0, end: 200), from: GeoCoordinate(latitude: 40.68, longitude: -73.97),
                to: GeoCoordinate(latitude: 40.681, longitude: -73.971))
        }
        let walk = GapKeeper.Walk(questions: questions)

        let left = FixOneWalkView.stillToAsk(of: walk, open: ["gap-2", "gap-4"])
        XCTAssertEqual(left.map { $0.id }, ["gap-2", "gap-4"],
                       "the two already answered are not asked again")

        // And a walk with nothing left shows its gaps rather than an empty
        // screen, so arriving at a finished walk still shows the walk.
        let done = FixOneWalkView.stillToAsk(of: walk, open: [])
        XCTAssertEqual(done.count, 4)
    }

    /// An old gap with a ride in it is still refused a walking route.
    ///
    /// The half of the first item that is easy to lose. Reading an old gap
    /// back out of a window of its own is what makes it answerable at all,
    /// and that same window is where the judge has to find the ride — so if
    /// the evidence were gathered without the activity history, every gap
    /// older than a week would be offered walking routes across journeys
    /// nobody walked, which is worse than not asking.
    @MainActor
    func testARideInAnOldGapIsStillRuledOut() async throws {
        let store = try store()
        let gaps = GapKeeper(store: store)
        let made = try walkWithAGap(in: store, daysAgo: 30)
        let waiting = gaps.evidenceForQuestions()
        var drove = try XCTUnwrap(waiting.slices.first)
        let gap = try XCTUnwrap(drove.gaps.first)

        // The same fixes, with Core Motion saying it was a vehicle. That is
        // what the stored activity history supplies on a real phone, and it
        // outlives Core Motion's own week exactly as the gap record does.
        drove.spells = [GapWitness.Spell(kind: .automotive,
                                         start: gap.start - 60,
                                         seconds: (gap.end - gap.start) + 120)]
        let (walks, rides) = GapKeeper.askable(
            from: GapKeeper.Evidence(slices: [drove]))
        XCTAssertFalse(rides.isEmpty, "the judge has to see the ride in an old window")
        let question = try XCTUnwrap(walks.first?.questions.first)
        XCTAssertEqual(question.id, made.id)

        let offer = try XCTUnwrap(SnapEngine.offers(
            for: [(id: question.id, gap: question.gap, witness: question.witness)],
            rides: rides).first)
        XCTAssertTrue(offer.routes.isEmpty,
                      "no walking route may be offered across a ride")
        // `mayDraw` is false, and that now decides what is *said* rather
        // than what is allowed: the screen reads "Reach thinks this was a
        // ride" and still offers to draw it. A gap the judge reads as a
        // train is sometimes the walk home from the station, and the
        // person was there. What stays refused is the suggestion, because
        // a suggestion Reach got wrong is one tap from being on the map.
        XCTAssertFalse(offer.mayDraw,
                       "the screen has to be told this looked like a ride")
    }

    /// A gap of today's is asked about too, which is the control for the
    /// test above: it has to be the age that changed and nothing else.
    @MainActor
    func testATodayGapIsAskedAbout() async throws {
        let store = try store()
        let gaps = GapKeeper(store: store)
        _ = try walkWithAGap(in: store, daysAgo: 0.1)
        XCTAssertEqual(GapKeeper.askable(from: gaps.evidenceForQuestions()).walks.count, 1)
    }

    // MARK: Confirming, relaunching, undoing

    /// Confirm a route; the map, the area, the percentages and the mileage
    /// all move. Take it back; they all move back.
    @MainActor
    func testConfirmingARouteChangesTheMapAndUndoingChangesItBack() async throws {
        let store = try store()
        let gaps = GapKeeper(store: store)
        _ = try walkWithAGap(in: store, daysAgo: 30)

        let before = try await mapNow(store, answers: [])
        XCTAssertGreaterThan(before.metresWalked, 0, "the recorded walk is on the map")

        // Answer it, with the first route offered.
        let (walks, rides) = GapKeeper.askable(from: gaps.evidenceForQuestions())
        let question = try XCTUnwrap(walks.first?.questions.first)
        let offers = SnapEngine.offers(
            for: [(id: question.id, gap: question.gap, witness: question.witness)],
            rides: rides)
        let offer = try XCTUnwrap(offers.first)
        try XCTSkipIf(offer.routes.isEmpty, "no route was offered: \(offer.reason)")
        gaps.keepYourAnswer(id: question.id, route: offer.routes[0],
                            shape: offer.shapes[0], metres: offer.lengths[0],
                            runs: offer.runs[0], drawn: false)

        let answers = gaps.decidedStretches()
        XCTAssertFalse(answers.isEmpty, "an answer reaches the map as stretches")
        await engine.answersChanged()
        let after = try await mapNow(store, answers: answers)

        XCTAssertGreaterThan(after.metresWalked, before.metresWalked,
                             "the mileage has to go up")
        XCTAssertGreaterThan(after.squareMetres, before.squareMetres,
                             "and the ground opened with it")
        XCTAssertGreaterThan(after.clearing.shapes.count, before.clearing.shapes.count,
                             "and there is more of it drawn than there was")
        if let was = before.progress, let now = after.progress {
            XCTAssertGreaterThan(now.cityOpenedSquareMetres, was.cityOpenedSquareMetres,
                                 "and the percentages are worked out from the same squares")
        }
        print(String(format: "GAPS confirmed: %.0f m -> %.0f m walked, "
                     + "%.0f -> %.0f square metres",
                     before.metresWalked, after.metresWalked,
                     before.squareMetres, after.squareMetres))

        // Relaunch: a new keeper over the same store still counts it.
        let reopened = GapKeeper(store: store)
        XCTAssertEqual(reopened.decidedStretches().count, answers.count,
                       "an answer survives being read back")
        await engine.answersChanged()
        let relaunched = try await mapNow(store, answers: reopened.decidedStretches())
        XCTAssertEqual(relaunched.metresWalked, after.metresWalked, accuracy: 1)

        // Undone: everything comes back down.
        reopened.undo(id: question.id)
        XCTAssertTrue(reopened.decidedStretches().isEmpty)
        await engine.answersChanged()
        let undone = try await mapNow(store, answers: reopened.decidedStretches())
        XCTAssertEqual(undone.metresWalked, before.metresWalked, accuracy: 1,
                       "the mileage comes back down")
        XCTAssertEqual(undone.squareMetres, before.squareMetres, accuracy: 1,
                       "and so does the ground")
    }

    /// With recording off there is no new fix, and nothing on the clock to
    /// run the snapping again — so an answer has to be enough on its own.
    ///
    /// This is the bug the whole item is about. The engine returns its last
    /// answer unchanged when nothing has moved, which is exactly the state
    /// of a phone that is not recording, so an answer was stored, counted
    /// for nothing, and appeared at the next launch.
    @MainActor
    func testAnAnswerShowsWithRecordingOff() async throws {
        let store = try store()
        let gaps = GapKeeper(store: store)
        _ = try walkWithAGap(in: store, daysAgo: 30)

        let first = try await mapNow(store, answers: [])
        // Nothing has changed: the engine hands back what it had.
        let again = try await mapNow(store, answers: [])
        XCTAssertEqual(again.metresWalked, first.metresWalked, accuracy: 0.001)

        let (walks, rides) = GapKeeper.askable(from: gaps.evidenceForQuestions())
        let question = try XCTUnwrap(walks.first?.questions.first)
        let offers = SnapEngine.offers(
            for: [(id: question.id, gap: question.gap, witness: question.witness)],
            rides: rides)
        let offer = try XCTUnwrap(offers.first)
        try XCTSkipIf(offer.routes.isEmpty, "no route was offered: \(offer.reason)")
        gaps.keepYourAnswer(id: question.id, route: offer.routes[0],
                            shape: offer.shapes[0], metres: offer.lengths[0],
                            runs: offer.runs[0], drawn: false)

        // Without being told, the cached answer comes back and the new
        // route is invisible — which is what used to happen.
        let stale = try await mapNow(store, answers: gaps.decidedStretches())
        XCTAssertEqual(stale.metresWalked, first.metresWalked, accuracy: 0.001,
                       "nothing moved, so the engine still has its last answer")

        // Told, it works it out again, with no fix having arrived.
        await engine.answersChanged()
        let fresh = try await mapNow(store, answers: gaps.decidedStretches())
        XCTAssertGreaterThan(fresh.metresWalked, first.metresWalked,
                             "an answer shows with recording off")
    }

    // MARK: The line it is drawn as

    /// A confirmed route is stored as one line, not a zigzag.
    @MainActor
    func testAConfirmedRouteIsStoredAsOneLine() async throws {
        let store = try store()
        let gaps = GapKeeper(store: store)
        _ = try walkWithAGap(in: store, daysAgo: 2)

        let (walks, rides) = GapKeeper.askable(from: gaps.evidenceForQuestions())
        let question = try XCTUnwrap(walks.first?.questions.first)
        let offer = try XCTUnwrap(SnapEngine.offers(
            for: [(id: question.id, gap: question.gap, witness: question.witness)],
            rides: rides).first)
        try XCTSkipIf(offer.routes.isEmpty, "no route was offered: \(offer.reason)")
        gaps.keepYourAnswer(id: question.id, route: offer.routes[0],
                            shape: offer.shapes[0], metres: offer.lengths[0],
                            runs: offer.runs[0], drawn: false)

        let shape = try XCTUnwrap(gaps.yourAnswers().first?.drawnShape())
        // Against the streets in the route, not the offered length: that
        // figure also carries the part-blocks at either end of the gap,
        // which the line does not and should not draw.
        let streets = streetMetres(offer.routes[0])
        let drawn = zip(shape, shape.dropFirst()).reduce(0.0) {
            $0 + Geo.distance($1.0, $1.1)
        }
        XCTAssertEqual(drawn, streets, accuracy: max(5, streets * 0.02),
                       "the line is as long as the streets it claims")
    }

    /// A line stored the old way is drawn again, and the answer itself is
    /// untouched.
    @MainActor
    func testAnOldZigzagIsRedrawnWithoutChangingTheAnswer() async throws {
        let store = try store()
        let gaps = GapKeeper(store: store)
        _ = try walkWithAGap(in: store, daysAgo: 2)

        let (walks, rides) = GapKeeper.askable(from: gaps.evidenceForQuestions())
        let question = try XCTUnwrap(walks.first?.questions.first)
        let offer = try XCTUnwrap(SnapEngine.offers(
            for: [(id: question.id, gap: question.gap, witness: question.witness)],
            rides: rides).first)
        try XCTSkipIf(offer.routes.count < 1, "no route was offered: \(offer.reason)")
        let route = offer.routes[0]

        // A stored line that disagrees with the route: the right shape with
        // its middle turned round, which is two jumps and a run backwards.
        //
        // Not the raw concatenation the old code produced, because whether
        // that comes out wrong depends on which way this particular network
        // happens to store these particular blocks, and for this route it
        // is all one way. That the raw concatenation does go wrong on a
        // real run of city blocks is measured in ReachCore's own
        // `testAppendingThePointsRawDrawsAZigzag`; what is being measured
        // here is the repair, whose promise is that a stored line is
        // written again from the route it came from.
        let right = network.shape(of: route, startingNear: question.gap.before.coordinate)
        try XCTSkipIf(right.count < 9, "too few points to turn the middle round")
        let third = right.count / 3
        var zigzag = Array(right[0..<third])
        zigzag += Array(right[third..<(third * 2)]).reversed()
        zigzag += Array(right[(third * 2)...])
        let zigzagMetres = zip(zigzag, zigzag.dropFirst()).reduce(0.0) {
            $0 + Geo.distance($1.0, $1.1)
        }
        gaps.keepYourAnswer(id: question.id, route: route, shape: zigzag,
                            metres: offer.lengths[0], runs: offer.runs[0], drawn: true)
        let was = try XCTUnwrap(gaps.yourAnswers().first)
        let chosen = was.chosenRoute
        let confirmedAt = was.confirmedAt
        let drawnByHand = was.drawnByHand

        let lines = SnapEngine.relined(
            GapKeeper.answeredRoutes(from: gaps.evidenceForRelining()))
        XCTAssertEqual(lines.count, 1)
        gaps.keepRelined(lines)

        let now = try XCTUnwrap(gaps.yourAnswers().first)
        let shape = try XCTUnwrap(now.drawnShape())
        let drawn = zip(shape, shape.dropFirst()).reduce(0.0) {
            $0 + Geo.distance($1.0, $1.1)
        }
        let streets = streetMetres(route)
        XCTAssertGreaterThan(zigzagMetres, streets * 1.1,
                             "the old line has to be visibly wrong, or this proves nothing")
        XCTAssertEqual(drawn, streets, accuracy: max(5, streets * 0.02),
                       "the line is laid out in walking order now")
        XCTAssertEqual(now.chosenRoute, chosen, "the route answered is untouched")
        XCTAssertEqual(now.confirmedAt, confirmedAt, "and so is when it was answered")
        XCTAssertEqual(now.drawnByHand, drawnByHand)
    }

    // MARK: No, and taking it back

    @MainActor
    func testNoCanBeTakenBack() throws {
        let store = try store()
        let gaps = GapKeeper(store: store)
        let made = try walkWithAGap(in: store, daysAgo: 30)

        gaps.keepNo(id: made.id)
        XCTAssertEqual(gaps.notWalked().count, 1, "it shows in the not-walked list")
        XCTAssertTrue(GapKeeper.askable(from: gaps.evidenceForQuestions()).walks.isEmpty,
                      "and stops being asked")

        gaps.undo(id: made.id)
        XCTAssertTrue(gaps.notWalked().isEmpty)
        XCTAssertEqual(GapKeeper.askable(from: gaps.evidenceForQuestions()).walks.count, 1,
                       "undoing a no asks the question again")
    }
}

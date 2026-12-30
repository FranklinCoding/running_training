import XCTest
@testable import ReachCore

/// Offering routes for somebody to confirm.
///
/// The standard here is not the one guessing is held to. Guessing has to
/// be right unchecked, and on fresh ground it managed 92.7%, which is why
/// it is off. A suggestion is a question, so it may be wrong — what it may
/// never be is a question about a stretch that was ridden, because people
/// say yes to things, and a bus route confirmed by a tired thumb is the
/// same wrong street in the end.
final class RouteSuggesterTests: XCTestCase {
    private func network() throws -> StreetNetwork { try BundledNetwork.required() }

    private func sample(_ t: Double, _ at: GeoCoordinate,
                        accuracy: Double = 10) -> LocationSample {
        LocationSample(timestamp: t, latitude: at.latitude, longitude: at.longitude,
                       horizontalAccuracy: accuracy, speed: -1, course: -1)
    }

    /// A gap down a street, with a pedometer that agrees with it.
    private func walkedGap(in network: StreetNetwork, minutes: Double = 5)
        throws -> (gap: Gap, witness: GapWitness, metres: Double) {
        let seed = GeoCoordinate(latitude: 40.6815, longitude: -73.9771)
        let start = try XCTUnwrap(network.edges(near: seed, radius: 200).sorted().first)
        var edges = [start]
        var node = network.edges[Int(start)].to
        while edges.count < 4 {
            guard let next = network.outgoing(node).sorted().first(where: {
                !edges.contains($0) && network.name(of: $0) != nil
            }) else { break }
            edges.append(next)
            let e = network.edges[Int(next)]
            node = e.from == node ? e.to : e.from
        }
        var path: [GeoCoordinate] = []
        for edge in edges {
            for point in network.points(of: edge) where path.last != point { path.append(point) }
        }
        guard path.count >= 2 else { throw XCTSkip("no run near the seed") }
        var metres = 0.0
        for (a, b) in zip(path, path.dropFirst()) { metres += Geo.distance(a, b) }
        let seconds = minutes * 60
        let gap = Gap(before: sample(1_000, path[0]),
                      after: sample(1_000 + seconds, path[path.count - 1]))
        let witness = GapWitness(
            start: gap.start, end: gap.end,
            steps: Int(metres * 1.38), metres: metres,
            spells: [.init(kind: .walking, start: gap.start, seconds: gap.seconds)])
        return (gap, witness, metres)
    }

    func testUpToThreeRoutesAreOffered() throws {
        let network = try network()
        let made = try walkedGap(in: network)
        let suggestion = RouteGuesser(network: network).suggest(made.gap, witness: made.witness)
        XCTAssertLessThanOrEqual(suggestion.routes.count, RouteGuesser.mostSuggestions,
                                 "never more than three at once")
        XCTAssertEqual(suggestion.routes.count, suggestion.lengths.count)
        XCTAssertTrue(suggestion.mayDraw, "a walked gap may always be drawn by hand")
        if !suggestion.isEmpty {
            XCTAssertFalse(suggestion.reason.isEmpty, "a question needs a reason under it")
        }
    }

    /// Where guessing refuses, asking may still offer something.
    ///
    /// This is the whole point of the feature: the guesser's bar is "right
    /// unchecked", and a route it cannot be sure of is often one somebody
    /// would recognise at a glance.
    func testAskingOffersWhereGuessingRefuses() throws {
        let network = try network()
        let made = try walkedGap(in: network)
        let guesser = RouteGuesser(network: network)
        let guess = guesser.guess(made.gap, witness: made.witness)
        let suggestion = guesser.suggest(made.gap, witness: made.witness)
        if guess.verdict != .filled {
            XCTAssertFalse(suggestion.isEmpty,
                           "a gap the guesser would not fill is still worth asking about")
        }
    }

    // MARK: What must never be offered

    func testNothingIsOfferedAcrossAVehicle() throws {
        let network = try network()
        let made = try walkedGap(in: network)
        var witness = made.witness
        witness.spells = [.init(kind: .automotive, start: made.gap.start,
                                seconds: made.gap.seconds)]
        let suggestion = RouteGuesser(network: network).suggest(made.gap, witness: witness)
        XCTAssertTrue(suggestion.isEmpty, "a drive is not offered a walking route")
        XCTAssertFalse(suggestion.mayDraw, "nor offered to be drawn as one")
    }

    /// The subway case, which Core Motion cannot see.
    ///
    /// Underground the phone reports stationary, unknown or walking, so
    /// the witness looks exactly like a walk. What rules it out is the
    /// judge's own reading of where the fixes went, handed in here.
    func testNothingIsOfferedAcrossARideTheJudgeFound() throws {
        let network = try network()
        let made = try walkedGap(in: network)
        let ride = TravelJudge.Stretch(travel: .riding,
                                       start: made.gap.start - 10,
                                       end: made.gap.end + 10)
        let suggestion = RouteGuesser(network: network)
            .suggest(made.gap, witness: made.witness, rides: [ride])
        XCTAssertTrue(suggestion.isEmpty,
                      "a stretch the judge called a ride is never offered a walking route")
        XCTAssertFalse(suggestion.mayDraw)
        // And Core Motion on its own would have allowed it, which is why
        // the judge has to be asked.
        XCTAssertFalse(RouteGuesser(network: network)
            .suggest(made.gap, witness: made.witness).mayDraw == false,
                       "Core Motion alone saw nothing wrong with this gap")
    }

    func testNothingIsOfferedWithNoEvidenceButDrawingStillIs() throws {
        let network = try network()
        let made = try walkedGap(in: network)
        let nothing = GapWitness(start: made.gap.start, end: made.gap.end, asked: false)
        let suggestion = RouteGuesser(network: network).suggest(made.gap, witness: nothing)
        XCTAssertTrue(suggestion.isEmpty, "nothing known, nothing offered")
        XCTAssertTrue(suggestion.mayDraw,
                      "but the person may still say where they went")
    }

    func testTheSameGapAlwaysGivesTheSameOffers() throws {
        let network = try network()
        let made = try walkedGap(in: network)
        let guesser = RouteGuesser(network: network)
        let first = guesser.suggest(made.gap, witness: made.witness)
        for _ in 0..<4 {
            XCTAssertEqual(guesser.suggest(made.gap, witness: made.witness), first,
                           "asking twice must not give two different answers")
        }
    }

    // MARK: Drawing one by hand

    func testADrawnLineFollowsRealStreets() throws {
        let network = try network()
        let made = try walkedGap(in: network)
        let guesser = RouteGuesser(network: network)
        let drawn = try XCTUnwrap(guesser.draw(through: [made.gap.before.coordinate,
                                                         made.gap.after.coordinate]),
                                  "two taps on a street should give a route")
        XCTAssertFalse(drawn.route.isEmpty)
        XCTAssertGreaterThan(drawn.metres, 0)
        // Every point of the line is on the network it came from.
        for point in drawn.shape {
            let near = network.edges(near: point, radius: 5)
            XCTAssertFalse(near.isEmpty, "a drawn line may never leave the streets")
        }
    }

    func testADrawnLineKeepsTheWholeOfEachStreet() throws {
        let network = try network()
        let made = try walkedGap(in: network)
        let guesser = RouteGuesser(network: network)
        let drawn = try XCTUnwrap(guesser.draw(through: [made.gap.before.coordinate,
                                                         made.gap.after.coordinate]))
        let runs = guesser.runs(forDrawn: drawn.route)
        XCTAssertEqual(runs.count, drawn.route.count)
        for run in runs {
            XCTAssertEqual(run.from, 0, accuracy: 0.001)
            XCTAssertEqual(run.to, Double(network.edges[Int(run.edge)].length), accuracy: 0.001)
            XCTAssertEqual(run.confidence, 1.0, accuracy: 0.001,
                           "what somebody says they walked is not a doubtful stretch")
        }
    }

    func testTapsInTheMiddleOfNowhereDrawNothing() throws {
        let network = try network()
        // The Atlantic, a long way from any street in the bundle.
        let sea = GeoCoordinate(latitude: 39.5, longitude: -70.0)
        let drawn = RouteGuesser(network: network)
            .draw(through: [sea, GeoCoordinate(latitude: 39.51, longitude: -70.01)])
        XCTAssertNil(drawn, "a line is never invented where there are no streets")
    }

    func testOneTapIsNotALine() throws {
        let network = try network()
        let made = try walkedGap(in: network)
        XCTAssertNil(RouteGuesser(network: network).draw(through: [made.gap.before.coordinate]),
                     "one tap is a point, not a route")
    }
}

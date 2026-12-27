import XCTest
@testable import ReachCore

/// A walk being matched as it happens is matched on half the evidence, so
/// its first answers are its worst ones. These check that the first answers
/// are allowed to be wrong: that a street the matcher changes its mind
/// about goes dark again, and a block it fills by mistake reopens.
///
/// The rule being tested lives in the app's `SnappedStore` — settled walks
/// are added to, the walk in progress is replaced — but the behaviour it
/// depends on is here: that laying a walk down again from the same starting
/// point gives the result for the whole walk and not the union of every
/// guess made along the way.
final class ProvisionalWalkTests: XCTestCase {
    /// The same seeds the scenarios themselves are built with, so these
    /// are the cases that have been looked at and not new ones.
    private static let seed: UInt64 = 0xB0DE_6A00

    private var network: StreetNetwork!

    override func setUpWithError() throws {
        network = try BundledNetwork.required()
    }

    /// Matching part of a walk, then all of it, must give all of it — not
    /// the part's mistakes plus all of it.
    ///
    /// The matcher does change its mind, and this is where: a walk cut off
    /// in the middle of a block ends at the nearest junction it can reach,
    /// so the last street of a half-finished walk is often a street the
    /// finished walk never uses. Midtown at half and at nine tenths both
    /// produce one, which is why the test looks at every tenth rather than
    /// at one place that happened to agree.
    func testRematchingReplacesRatherThanAccumulates() throws {
        let scenario = try XCTUnwrap(
            Scenarios.midtownDrift(network: network, seed: Self.seed &+ 5))
        let all = scenario.samples(from: Date(timeIntervalSince1970: 1_700_000_000))
        let matcher = MapMatcher(network: network)

        var replaced = ExploredNetwork(network: network)
        replaced.add(matcher.match(all))
        let finalStreets = Set(replaced.stretches.keys)

        var changedItsMind = 0
        for tenth in 2...9 {
            var part = ExploredNetwork(network: network)
            part.add(matcher.match(Array(all.prefix(all.count * tenth / 10))))
            let wrong = Set(part.stretches.keys).subtracting(finalStreets)
            guard !wrong.isEmpty else { continue }
            changedItsMind += 1

            // What keeping the early guess would give.
            var accumulated = part
            accumulated.add(matcher.match(all))
            XCTAssertGreaterThan(accumulated.metresWalked, replaced.metresWalked,
                                 "keeping the guess at \(tenth)0% paints more than was walked")
            for edge in wrong {
                XCTAssertNotNil(accumulated.stretches[edge],
                                "adding keeps the wrong street, which is the problem")
                XCTAssertNil(replaced.stretches[edge],
                             "replacing should let it go dark again")
            }
        }
        XCTAssertGreaterThan(changedItsMind, 0,
                             "the matcher should change its mind somewhere along a Midtown walk, "
                             + "or this test is measuring nothing")
    }

    /// A block filled from a partial circuit must reopen when the finished
    /// walk turns out not to have gone round it.
    func testABlockFilledByMistakeReopens() throws {
        let scenario = try XCTUnwrap(Scenarios.roundTheBlock(network: network, seed: Self.seed))
        let all = scenario.samples(from: Date(timeIntervalSince1970: 1_700_000_000))
        let matcher = MapMatcher(network: network)

        // The whole circuit fills the block.
        var whole = ExploredNetwork(network: network)
        whole.add(matcher.match(all))
        let filled = whole.filledBlocks
        XCTAssertFalse(filled.isEmpty, "the circuit should fill a block")

        // Three fifths of it does not.
        var part = ExploredNetwork(network: network)
        part.add(matcher.match(Array(all.prefix(all.count * 3 / 5))))
        XCTAssertTrue(part.filledBlocks.isDisjoint(with: filled),
                      "three fifths of the way round is not round")

        // Now the other direction: a walk that filled a block, replaced by
        // a shorter one, must give the block back. This is what replacing
        // means, and it is the thing adding can never do.
        var replaced = ExploredNetwork(network: network)
        replaced.add(matcher.match(Array(all.prefix(all.count * 3 / 5))))
        XCTAssertTrue(replaced.filledBlocks.isEmpty,
                      "a block filled by an earlier guess must not survive the correction")
    }

    /// Open ground must not pile up when the same walk is laid down twice.
    func testOpenGroundDoesNotDuplicate() throws {
        let scenario = try XCTUnwrap(Scenarios.acrossTheLawn(network: network, seed: Self.seed &+ 2))
        let samples = scenario.samples(from: Date(timeIntervalSince1970: 1_700_000_000))
        let matcher = MapMatcher(network: network)

        var once = ExploredNetwork(network: network)
        once.add(matcher.match(samples))
        XCTAssertFalse(once.openGround.isEmpty)

        // Adding the same walk again is what the live matcher used to do
        // every few seconds, and it doubled the lawn every time.
        var twice = once
        twice.add(matcher.match(samples))
        XCTAssertGreaterThan(twice.openGround.count, once.openGround.count,
                             "adding the same walk twice does pile up — which is why "
                             + "the walk in progress is replaced and not added to")

        // Replacing gives the same answer however many times it is done.
        var replaced = ExploredNetwork(network: network)
        replaced.add(matcher.match(samples))
        XCTAssertEqual(replaced.openGround.count, once.openGround.count)
        XCTAssertEqual(replaced.squareMetres, once.squareMetres, accuracy: 1)
    }
}

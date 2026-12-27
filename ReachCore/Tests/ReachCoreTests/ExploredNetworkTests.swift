import XCTest
@testable import ReachCore

/// Blocks filling in, open ground, and the figures agreeing with the picture.
final class ExploredNetworkTests: XCTestCase {
    private func network() throws -> StreetNetwork { try BundledNetwork.required() }

    /// A real block of about the given size, with its boundary.
    private func block(in network: StreetNetwork, acres: ClosedRange<Double>,
                       near centre: GeoCoordinate? = nil) -> Int32? {
        let acre = 4046.86
        for index in network.blocks.indices {
            let area = network.blocks[index].area / acre
            guard acres.contains(area) else { continue }
            let boundary = network.boundary(of: index)
            guard boundary.count >= 3, boundary.count <= 6 else { continue }
            if let centre {
                let point = network.points(of: boundary[0])[0]
                guard StreetNetwork.metres(point, centre) < 3_000 else { continue }
            }
            return Int32(index)
        }
        return nil
    }

    /// Walks round a block the way a person does: along the pavement, a few
    /// metres outside the block's own outline, all the way round.
    ///
    /// Following the outline rather than a list of sidewalk edges matters. A
    /// sidewalk is chopped into a piece per crossing, so "walk each side's
    /// first sidewalk" covers a corner of each side and nothing else — which
    /// is not what going round a block is.
    func ringWalk(_ block: Int32, in network: StreetNetwork,
                  fraction: Double = 1.0, drift: Double = 6) -> [LocationSample] {
        aroundTheBlock(block, in: network, fraction: fraction, drift: drift)
    }

    private func aroundTheBlock(_ block: Int32, in network: StreetNetwork,
                                fraction: Double = 1.0, drift: Double = 6) -> [LocationSample] {
        let ring = network.ring(of: Int(block))
        guard ring.count >= 4 else { return [] }

        // How far round to go, by length rather than by corner count.
        var total = 0.0
        for step in 1..<ring.count { total += StreetNetwork.metres(ring[step - 1], ring[step]) }
        let target = total * fraction

        let walker = MapMatcherTests()
        var samples: [LocationSample] = []
        var time = 1_000_000.0
        var walked = 0.0
        for step in 1..<ring.count {
            guard walked < target else { break }
            let a = ring[step - 1], b = ring[step]
            let metres = StreetNetwork.metres(a, b)
            guard metres > 1 else { continue }
            // Outside the outline by a few metres: the pavement, not the
            // middle of the block.
            let end = min(1, (target - walked) / metres)
            let piece = walker.walk(nudgedOut(a, from: b, by: 5, ring: ring),
                                    nudgedOut(Geo.interpolate(a, b, fraction: end), from: a,
                                              by: 5, ring: ring),
                                    drift: drift, start: time, seed: UInt64(step) &+ 3)
            samples.append(contentsOf: piece)
            time = (piece.last?.timestamp ?? time) + 3
            walked += metres * end
        }
        return samples
    }

    /// A point moved a little way outside a ring, away from its middle.
    private func nudgedOut(_ point: GeoCoordinate, from other: GeoCoordinate,
                           by metres: Double, ring: [GeoCoordinate]) -> GeoCoordinate {
        var latitude = 0.0, longitude = 0.0
        for corner in ring { latitude += corner.latitude; longitude += corner.longitude }
        let middle = GeoCoordinate(latitude: latitude / Double(ring.count),
                                   longitude: longitude / Double(ring.count))
        let away = StreetNetwork.metres(point, middle)
        guard away > 0.5 else { return point }
        let scale = (away + metres) / away
        return GeoCoordinate(latitude: middle.latitude + (point.latitude - middle.latitude) * scale,
                             longitude: middle.longitude + (point.longitude - middle.longitude) * scale)
    }

    // MARK: Blocks

    func testWalkingAllTheWayRoundABlockFillsIt() throws {
        let network = try network()
        let matcher = MapMatcher(network: network)
        let block = try XCTUnwrap(block(in: network, acres: 1.5...3.0),
                                  "there should be an ordinary city block")

        var explored = ExploredNetwork(network: network)
        explored.add(matcher.match(aroundTheBlock(block, in: network)))

        XCTAssertGreaterThanOrEqual(explored.perimeterWalked(of: block), ExploredNetwork.blockThreshold,
                                    "walking every side should be walking the whole way round")
        XCTAssertTrue(explored.filledBlocks.contains(block), "and the block should fill in")
    }

    func testWalkingMostOfTheWayRoundDoesNotFillIt() throws {
        let network = try network()
        let matcher = MapMatcher(network: network)
        // Three fifths of the way round a block: short of the ninety
        // hundredths that fills it.
        var found: Int32?
        for index in network.blocks.indices where network.blocks[index].area < 3 * 4046.86 {
            if network.boundary(of: index).count == 4 { found = Int32(index); break }
        }
        let block = try XCTUnwrap(found)

        var explored = ExploredNetwork(network: network)
        explored.add(matcher.match(aroundTheBlock(block, in: network, fraction: 0.6)))

        XCTAssertLessThan(explored.perimeterWalked(of: block), ExploredNetwork.blockThreshold)
        XCTAssertFalse(explored.filledBlocks.contains(block),
                       "three fifths of the way round is not all the way round")
    }

    func testABlockFillsOverSeveralWalks() throws {
        let network = try network()
        let matcher = MapMatcher(network: network)
        var found: Int32?
        for index in network.blocks.indices where network.blocks[index].area < 3 * 4046.86 {
            if network.boundary(of: index).count == 4 { found = Int32(index); break }
        }
        let block = try XCTUnwrap(found)
        let boundary = network.boundary(of: Int(block))

        _ = boundary
        var explored = ExploredNetwork(network: network)
        // A side a day, corner to corner, four days apart — which is how
        // somebody actually comes to know a block. Not quarters of one walk:
        // a person who walks a side walks all of it, and cutting the samples
        // mid-pavement tests the slicing rather than the filling.
        let ring = network.ring(of: Int(block))
        for (day, corner) in ring.dropLast().enumerated() {
            let next = ring[(day + 1) % ring.count]
            guard StreetNetwork.metres(corner, next) > 8 else { continue }
            let samples = MapMatcherTests().walk(
                nudgedOut(corner, from: next, by: 5, ring: ring),
                nudgedOut(next, from: corner, by: 5, ring: ring),
                drift: 6, start: 1_000_000 + Double(day) * 86_400, seed: UInt64(day) &+ 5)
            guard samples.count >= 2 else { continue }
            explored.add(matcher.match(samples))
        }
        XCTAssertTrue(explored.filledBlocks.contains(block),
                      "a side a day is still all the way round")
    }

    func testCirclingAParkDoesNotFillIt() throws {
        let network = try network()
        // Nothing over ten acres fills, however completely it is walked. The
        // path round Prospect Park opens the path.
        let acre = 4046.86
        var big = 0
        for index in network.blocks.indices where network.blocks[index].area > 10 * acre {
            big += 1
        }
        XCTAssertGreaterThan(big, 100, "a city has places bigger than ten acres")

        // Pretend the whole boundary of a big one was walked, and check it
        // still does not fill.
        var found: Int?
        for index in network.blocks.indices where network.blocks[index].area > 12 * acre {
            if network.boundary(of: index).count >= 3 { found = index; break }
        }
        let block = Int32(try XCTUnwrap(found))
        var explored = ExploredNetwork(network: network)
        let matcher = MapMatcher(network: network)
        explored.add(matcher.match(aroundTheBlock(block, in: network)))
        XCTAssertFalse(explored.filledBlocks.contains(block),
                       "a place this size fills path by path, not all at once")
    }

    // MARK: What is drawn is what is counted

    func testEveryOpeningIsDrawable() throws {
        let network = try network()
        let matcher = MapMatcher(network: network)
        let block = try XCTUnwrap(block(in: network, acres: 1.5...3.0))
        var explored = ExploredNetwork(network: network)
        explored.add(matcher.match(aroundTheBlock(block, in: network)))

        var corridors = 0, blocks = 0
        for opening in explored.openings() {
            switch opening {
            case .corridor(let points, let width):
                corridors += 1
                XCTAssertGreaterThanOrEqual(points.count, 2)
                XCTAssertGreaterThan(width, 0)
            case .block(let ring):
                blocks += 1
                XCTAssertGreaterThanOrEqual(ring.count, 4)
            case .ground(let points, let width), .unsure(let points, let width):
                XCTAssertGreaterThanOrEqual(points.count, 2)
                XCTAssertGreaterThan(width, 0)
            }
        }
        XCTAssertGreaterThan(corridors, 0)
        XCTAssertEqual(blocks, 1, "the filled block is one of the things drawn")
    }

    func testWalkingTheSameStreetTwiceCountsOnce() throws {
        let network = try network()
        let matcher = MapMatcher(network: network)
        let there = walk(network, from: 40.681524, -73.977124, to: 40.682442, -73.979445)
        var explored = ExploredNetwork(network: network)
        explored.add(matcher.match(there))
        let after = explored.stretches.values.reduce(0) { $0 + $1.coveredLength }

        // The same walk again, a week later.
        explored.add(matcher.match(there.map {
            LocationSample(timestamp: $0.timestamp + 604_800, latitude: $0.latitude,
                           longitude: $0.longitude, horizontalAccuracy: $0.horizontalAccuracy,
                           speed: $0.speed, course: $0.course)
        }))
        let twice = explored.stretches.values.reduce(0) { $0 + $1.coveredLength }
        XCTAssertEqual(twice, after, accuracy: 1,
                       "walking a street again does not make it longer")
    }

    func testFractionNeverPassesOne() throws {
        let network = try network()
        var explored = ExploredNetwork(network: network)
        // Hand it the same stretch over and over, including past the end of
        // the edge, and it still cannot claim more than all of it.
        var leg = MapMatcher.Leg()
        let edge: Int32 = 0
        let length = network.edges[0].length
        leg.runs = (0..<6).map { _ in MapMatcher.Run(edge: edge, from: -50, to: length + 50) }
        explored.add(leg)
        XCTAssertEqual(explored.stretches[edge]?.fraction ?? 0, 1, accuracy: 0.0001)
        XCTAssertLessThanOrEqual(explored.stretches[edge]?.coveredLength ?? 0, length + 0.01)
    }

    func testIntervalsMergeIntoOne() {
        let merged = ExploredNetwork.merge([
            .init(from: 0, to: 10), .init(from: 9, to: 20), .init(from: 40, to: 50),
            .init(from: 19, to: 41)
        ])
        XCTAssertEqual(merged.count, 1, "overlapping and touching stretches are one stretch")
        XCTAssertEqual(merged[0].from, 0)
        XCTAssertEqual(merged[0].to, 50)
    }

    private func walk(_ network: StreetNetwork, from fromLatitude: Double, _ fromLongitude: Double,
                      to toLatitude: Double, _ toLongitude: Double) -> [LocationSample] {
        MapMatcherTests().walk(GeoCoordinate(latitude: fromLatitude, longitude: fromLongitude),
                               GeoCoordinate(latitude: toLatitude, longitude: toLongitude),
                               drift: 6)
    }
}

/// What survives being put away and brought back.
///
/// The cache is the only thing standing between reopening the app and
/// snapping a year of walking again, so what it leaves out is invisible
/// until somebody notices their uncertain areas have gone and their first
/// walk is dated 1970.
final class KeepsakeTests: XCTestCase {
    private func network() throws -> StreetNetwork { try BundledNetwork.required() }

    /// A walk with all four kinds in it: lit streets, a filled block,
    /// doubtful stretches and soft ground.
    private func walked(_ network: StreetNetwork) throws -> ExploredNetwork {
        let matcher = MapMatcher(network: network)
        var explored = ExploredNetwork(network: network)
        for scenario in Scenarios.all(network: network) {
            explored.add(matcher.match(
                scenario.samples(from: Date(timeIntervalSince1970: 1_700_000_000))))
        }
        return explored
    }

    func testEverythingComesBackTheSame() throws {
        let network = try network()
        let before = try walked(network)
        XCTAssertFalse(before.unsure.isEmpty, "the scenarios should include doubtful walking")
        XCTAssertFalse(before.openGround.isEmpty, "and some soft ground")
        XCTAssertFalse(before.filledBlocks.isEmpty, "and a filled block")

        // Through the same encoder the cache uses, so a type that cannot
        // survive JSON fails here rather than on somebody's phone.
        let written = try JSONEncoder().encode(before.keepsake)
        let read = try JSONDecoder().decode(ExploredNetwork.Keepsake.self, from: written)
        var after = ExploredNetwork(network: network)
        after.restore(read)

        XCTAssertEqual(after.unsure.count, before.unsure.count, "uncertain areas")
        XCTAssertEqual(after.openGround.count, before.openGround.count, "soft ground")
        XCTAssertEqual(after.filledBlocks, before.filledBlocks, "filled blocks")
        XCTAssertEqual(after.squareMetres, before.squareMetres, accuracy: 1, "the map")
        XCTAssertEqual(after.metresWalked, before.metresWalked, accuracy: 1, "the mileage")
    }

    func testTheDaysComeBackToo() throws {
        let network = try network()
        let before = try walked(network)
        var after = ExploredNetwork(network: network)
        after.restore(before.keepsake)

        // Several counting squares can fall in one hexagon, so the cell
        // alone does not order them; the day breaks the tie.
        func inOrder(_ cells: [MapProgress.OpenedSquare]) -> [MapProgress.OpenedSquare] {
            cells.sorted {
                $0.cell != $1.cell ? $0.cell < $1.cell : $0.firstOpened < $1.firstOpened
            }
        }
        let was = inOrder(before.openedCells())
        let now = inOrder(after.openedCells())
        XCTAssertEqual(now.count, was.count, "the same squares")
        XCTAssertEqual(now.map(\.cell), was.map(\.cell))
        XCTAssertEqual(now.map { $0.firstOpened.timeIntervalSince1970 },
                       was.map { $0.firstOpened.timeIntervalSince1970 },
                       "and each one opened on the same day as before")
        // The thing that goes wrong when a day is missing.
        let earliest = try XCTUnwrap(now.map(\.firstOpened).min())
        XCTAssertGreaterThan(earliest.timeIntervalSince1970, 1_600_000_000,
                             "nothing should come back dated 1970")
    }

    func testDroppingAShapeDropsItsDay() throws {
        // A shape too short to draw must take its day with it, or every
        // day after it is paired with the wrong shape.
        var kept = ExploredNetwork.Keepsake()
        kept.ground = [[1, 2], [40.6, -73.9, 40.61, -73.9], [40.7, -73.95, 40.71, -73.95]]
        kept.groundWhen = [100, 200, 300]
        let (shapes, days) = ExploredNetwork.shapes(kept.ground, when: kept.groundWhen)
        XCTAssertEqual(shapes.count, 2, "the one-point shape is dropped")
        XCTAssertEqual(days, [200, 300], "and its day with it")
    }
}

/// Soft ground is for ground, not for the phone being wrong.
final class VergeTests: XCTestCase {
    private func network() throws -> StreetNetwork { try BundledNetwork.required() }

    /// A walk straight down an avenue, with a handful of fixes thrown
    /// fifteen metres into the verge, must not open a blob beside it.
    /// That is what the bumps along Flatbush Avenue were.
    func testStrayFixesBesideAWalkedStreetOpenNothing() throws {
        let network = try network()
        let matcher = MapMatcher(network: network)
        let scenario = try XCTUnwrap(Scenarios.roundTheBlock(network: network,
                                                             seed: 0xB0DE_6A00))
        var samples = scenario.samples(from: Date(timeIntervalSince1970: 1_700_000_000))
        try XCTSkipIf(samples.count < 20, "no circuit near Bergen Street")

        // Three fixes in a row thrown sideways, which is what a phone does
        // beside a tall building or under a tree.
        let sideways = 15.0 / StreetNetwork.metresPerDegree
        for index in 8...10 { samples[index].latitude += sideways }

        var explored = ExploredNetwork(network: network)
        explored.add(matcher.match(samples))

        let blobs = explored.openings().filter {
            if case .ground = $0 { return true }
            return false
        }
        XCTAssertTrue(blobs.isEmpty,
                      "a few fixes in the verge of a street being walked are the street")
    }

    /// And the opposite: really leaving the street still opens ground, or
    /// the rule has eaten the feature it was meant to tidy.
    func testWalkingWellOffTheStreetStillOpensGround() throws {
        let network = try network()
        let matcher = MapMatcher(network: network)
        let scenario = try XCTUnwrap(Scenarios.acrossTheLawn(network: network,
                                                             seed: 0xB0DE_6A02))
        var explored = ExploredNetwork(network: network)
        explored.add(matcher.match(
            scenario.samples(from: Date(timeIntervalSince1970: 1_700_000_000))))

        let blobs = explored.openings().filter {
            if case .ground = $0 { return true }
            return false
        }
        XCTAssertFalse(blobs.isEmpty, "crossing a lawn is still crossing a lawn")
    }
}

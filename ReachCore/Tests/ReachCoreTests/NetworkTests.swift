import XCTest
@testable import ReachCore

/// The bundled network, and the matching done against it.
///
/// Loaded from the repository rather than from a copy, so these test the file
/// the app actually ships. If `Reach/Resources/Network.bin` has not been built
/// yet — a fresh clone, before `tools/build-network` has run — every test here
/// skips rather than fails, because a missing build product is not a bug in
/// the code under test.
final class NetworkTests: XCTestCase {
    private func requireNetwork() throws -> StreetNetwork { try BundledNetwork.required() }

    // MARK: The file

    func testTheNetworkIsWholeAndPlausible() throws {
        let network = try requireNetwork()
        XCTAssertGreaterThan(network.nodes.count, 300_000, "a city this size has many junctions")
        XCTAssertGreaterThan(network.edges.count, 500_000)
        XCTAssertGreaterThan(network.blocks.count, 20_000, "New York has tens of thousands of blocks")

        // Every edge points at real nodes and has a real length.
        for index in stride(from: 0, to: network.edges.count, by: 997) {
            let edge = network.edges[index]
            XCTAssertLessThan(Int(edge.from), network.nodes.count)
            XCTAssertLessThan(Int(edge.to), network.nodes.count)
            XCTAssertGreaterThan(edge.length, 0)
            let points = network.points(of: Int32(index))
            XCTAssertGreaterThanOrEqual(points.count, 2)
            for point in points {
                XCTAssertGreaterThan(point.latitude, 40.4, "inside the city's box")
                XCTAssertLessThan(point.latitude, 41.0)
                XCTAssertGreaterThan(point.longitude, -74.4)
                XCTAssertLessThan(point.longitude, -73.6)
            }
            // The stored length matches the geometry it was measured from.
            var measured = 0.0
            for step in 1..<points.count {
                measured += StreetNetwork.metres(points[step - 1], points[step])
            }
            if edge.length < 650 {  // the length field saturates above this
                XCTAssertEqual(measured, edge.length, accuracy: max(1, measured * 0.02))
            }
        }
    }

    func testEveryKindOfWayIsThere() throws {
        let network = try requireNetwork()
        var counts: [StreetNetwork.Kind: Int] = [:]
        for edge in network.edges { counts[edge.kind, default: 0] += 1 }
        for kind in StreetNetwork.Kind.allCases {
            XCTAssertGreaterThan(counts[kind] ?? 0, 100,
                                 "\(kind) should be all over a city this size")
        }
        // Sidewalks dominate, because New York's are mapped one by one.
        XCTAssertGreaterThan(counts[.sidewalk] ?? 0, 100_000)
    }

    func testBlocksAreCityBlocks() throws {
        let network = try requireNetwork()
        let acre = 4046.86
        let areas = network.blocks.map(\.area).sorted()
        let middling = areas[areas.count / 2]
        // A Manhattan block is about 2 acres, a Brooklyn one a little more.
        XCTAssertGreaterThan(middling, 0.8 * acre)
        XCTAssertLessThan(middling, 6 * acre)
        // Most of them are fillable.
        let fillable = areas.filter { $0 <= ExploredNetwork.largestFilledBlock }.count
        XCTAssertGreaterThan(Double(fillable) / Double(areas.count), 0.85)

        // Each block's boundary is real edges, and its ring closes.
        for index in stride(from: 0, to: network.blocks.count, by: 211) {
            let boundary = network.boundary(of: index)
            // Two sides is a real block, not a broken one: a crescent and
            // the street it leaves and rejoins enclose the ground between
            // them, and there are hundreds of those in Queens.
            XCTAssertGreaterThanOrEqual(boundary.count, 2)
            for edge in boundary {
                XCTAssertLessThan(Int(edge), network.edges.count)
                XCTAssertTrue(network.edges[Int(edge)].kind.isRoad,
                              "only roads bound blocks")
            }
            let ring = network.ring(of: index)
            XCTAssertGreaterThanOrEqual(ring.count, 4)
            // The ring encloses roughly the area the block says it does.
            var twiceArea = 0.0
            for step in ring.indices {
                let a = ring[step], b = ring[(step + 1) % ring.count]
                twiceArea += (a.longitude * StreetNetwork.longitudeScale * b.latitude)
                    - (b.longitude * StreetNetwork.longitudeScale * a.latitude)
            }
            let metres = StreetNetwork.metresPerDegree
            let fromRing = abs(twiceArea) / 2 * metres * metres
            XCTAssertEqual(fromRing, network.blocks[index].area,
                           accuracy: max(60, network.blocks[index].area * 0.08),
                           "the ring drawn and the area counted are the same block")
        }
    }

    func testSidewalksKnowTheirStreet() throws {
        let network = try requireNetwork()
        var sidewalks = 0, placed = 0
        for edge in network.edges where edge.kind == .sidewalk {
            sidewalks += 1
            if edge.parent >= 0 { placed += 1 }
        }
        XCTAssertGreaterThan(Double(placed) / Double(sidewalks), 0.95,
                             "nearly every sidewalk belongs to a street")
        // And a street's servants are sidewalks, not other streets.
        for parent in stride(from: 0, to: min(network.edges.count, 20_000), by: 97).map({ Int32($0) }) {
            let servants = network.servants(of: parent)
            guard !servants.isEmpty else { continue }
            XCTAssertTrue(network.edges[Int(parent)].kind.isRoad)
            for servant in servants {
                XCTAssertFalse(network.edges[Int(servant)].kind.isRoad)
            }
        }
    }

    // MARK: Known places

    func testKnownStreetsAreWhereTheyShouldBe() throws {
        let network = try requireNetwork()
        let places: [(String, GeoCoordinate, String)] = [
            ("Times Square", GeoCoordinate(latitude: 40.7580, longitude: -73.9855), "Broadway"),
            ("Flatbush at Grand Army Plaza",
             GeoCoordinate(latitude: 40.6727, longitude: -73.9701), "Flatbush Avenue"),
            ("5th Avenue at 59th",
             GeoCoordinate(latitude: 40.7645, longitude: -73.9730), "5th Avenue"),
        ]
        for (place, coordinate, street) in places {
            let nearby = network.edges(near: coordinate, radius: 70)
            let names = Set(nearby.compactMap { network.name(of: $0) })
            XCTAssertTrue(names.contains(street),
                          "\(street) should be among the ways near \(place); found \(names.sorted().prefix(8))")
        }
    }

    func testTheNetworkIsConnectedAroundAJunction() throws {
        let network = try requireNetwork()
        // Walking out of a junction and back in should be possible: every
        // node an edge touches has that edge in its own list.
        for index in stride(from: 0, to: network.edges.count, by: 1_013) {
            let edge = network.edges[index]
            XCTAssertTrue(network.outgoing(edge.from).contains(Int32(index)))
            XCTAssertTrue(network.outgoing(edge.to).contains(Int32(index)))
        }
    }
}

/// The street map is read from the file as it is needed rather than built
/// into memory. That must change nothing about what it says.
final class MappedNetworkTests: XCTestCase {
    /// An index read from a file says exactly what the counted one says.
    ///
    /// This is the whole safety of the change: the counting still happens,
    /// once, and what is written down is its own answer. If these ever
    /// disagree, a walk would be snapped differently depending on whether
    /// the phone had been launched before.
    func testTheWrittenIndexSaysTheSameAsTheCountedOne() throws {
        let counted = try BundledNetwork.required()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let indexFile = directory.appendingPathComponent("index.bin")
        try counted.indexBytes().write(to: indexFile)

        var mapped = try BundledNetwork.bare()
        XCTAssertTrue(mapped.useIndex(at: indexFile), "the written index should be readable")

        // Every edge would take a while; every three hundredth is three
        // thousand of them, spread over the whole city.
        var checked = 0
        for edge in stride(from: 0, to: counted.edges.count, by: 311) {
            let e = Int32(edge)
            XCTAssertEqual(counted.servants(of: e), mapped.servants(of: e),
                           "sidewalks of edge \(e)")
            XCTAssertEqual(counted.blocksAlong(e), mapped.blocksAlong(e),
                           "blocks along edge \(e)")
            XCTAssertEqual(counted.edges[edge].from, mapped.edges[edge].from)
            XCTAssertEqual(counted.edges[edge].length, mapped.edges[edge].length, accuracy: 0.001)
            XCTAssertEqual(counted.points(of: e).count, mapped.points(of: e).count)
            checked += 1
        }
        for node in stride(from: 0, to: counted.nodes.count, by: 311) {
            XCTAssertEqual(counted.outgoing(Int32(node)), mapped.outgoing(Int32(node)),
                           "edges at node \(node)")
        }
        XCTAssertGreaterThan(checked, 1_000, "the check should cover the whole city")
    }

    /// And a walk snapped through the mapped index comes out the same,
    /// including where it crosses from one part of the city to another.
    func testAWalkIsSnappedTheSameEitherWay() throws {
        let counted = try BundledNetwork.required()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let indexFile = directory.appendingPathComponent("index.bin")
        try counted.indexBytes().write(to: indexFile)
        var mapped = try BundledNetwork.bare()
        XCTAssertTrue(mapped.useIndex(at: indexFile))

        for scenario in Scenarios.all(network: counted, seed: 0xB0DE_6A00) {
            let fixes = scenario.samples(from: Date(timeIntervalSince1970: 1_700_000_000))
            let a = MapMatcher(network: counted).match(fixes)
            let b = MapMatcher(network: mapped).match(fixes)
            XCTAssertEqual(a.count, b.count, "\(scenario.name): same number of legs")
            for (one, two) in zip(a, b) {
                XCTAssertEqual(one.runs.map(\.edge), two.runs.map(\.edge),
                               "\(scenario.name): same streets, in the same order")
            }
        }
    }
}

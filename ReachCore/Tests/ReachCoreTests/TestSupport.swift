import Foundation
import XCTest
@testable import ReachCore

enum Fixture {
    static func samples(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> [LocationSample] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "gpx", subdirectory: "Fixtures"),
                                "Missing fixture \(name).gpx", file: file, line: line)
        return try GPX.parse(Data(contentsOf: url))
    }
}

let barclays = GeoCoordinate(latitude: 40.6826, longitude: -73.9754)

func sample(_ t: Double, _ c: GeoCoordinate, accuracy: Double = 5) -> LocationSample {
    LocationSample(timestamp: t, latitude: c.latitude, longitude: c.longitude, horizontalAccuracy: accuracy)
}

/// A point `north`/`east` metres away from `c`.
func offset(_ c: GeoCoordinate, north: Double = 0, east: Double = 0) -> GeoCoordinate {
    GeoCoordinate(latitude: c.latitude + north / 111_320,
                  longitude: c.longitude + east / (111_320 * cos(c.latitude * .pi / 180)))
}

/// The bundled street network, loaded once for whichever test asks first.
///
/// Not in a test case's `setUp`: suites run in whatever order they run in,
/// and a network loaded in one suite's setup is nil in another's.
enum BundledNetwork {
    private static let loaded: Result<StreetNetwork, Error> = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Reach/Resources/Network.bin")
        do {
            // Counted here rather than read from a cache: a test run is a
            // fresh machine every time, and the counting is what the app
            // does once on a phone.
            var network = try StreetNetwork(data: Data(contentsOf: url, options: .mappedIfSafe))
            network.buildIndexIfNeeded()
            return .success(network)
        } catch {
            return .failure(error)
        }
    }()

    /// Skips rather than fails when the file has not been built: a fresh
    /// clone has not run `tools/build-network` yet, and that is not a bug in
    /// the code these tests cover.
    /// The same file with no index at all, for tests that want to attach
    /// one themselves.
    static func bare() throws -> StreetNetwork {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Reach/Resources/Network.bin")
        return try StreetNetwork(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    static func required() throws -> StreetNetwork {
        switch loaded {
        case .success(let network): return network
        case .failure(let error):
            throw XCTSkip("Reach/Resources/Network.bin is not built or would not load: \(error)")
        }
    }
}

// Test-data generation. Debug builds only: App Review guideline 2.3.1 forbids
// hidden features, so none of this may exist in a Release binary. `swift test`
// builds in debug, so the tests still see it.
#if DEBUG
import Foundation

/// How fast a synthetic outing moves.
///
/// Reach does not detect travel mode from a real track yet, so this only
/// decides the speed and accuracy of generated fixes. It is not stored
/// alongside recorded data and nothing in the recording path reads it.
public enum TravelMode: String, CaseIterable, Codable, Sendable {
    case walk
    case bike
    case drive

    /// Metres per second. Ordinary city paces, not records.
    public var metresPerSecond: Double {
        switch self {
        case .walk: return 1.4      // ~5 km/h
        case .bike: return 4.5      // ~16 km/h
        case .drive: return 11.0    // ~40 km/h, with lights
        }
    }

    /// Plausible horizontal accuracy, in metres. Comfortably inside
    /// `CoverageTracer`'s 40 m limit so generated walks always trace.
    public var horizontalAccuracy: Double {
        switch self {
        case .walk: return 5
        case .bike: return 7
        case .drive: return 9
        }
    }

    public var displayName: String {
        switch self {
        case .walk: return "Walk"
        case .bike: return "Bike"
        case .drive: return "Drive"
        }
    }
}

/// Turns a drawn or generated path into timestamped fixes that look like they
/// came from Core Location.
///
/// The output is deliberately plain `LocationSample`s: test mode feeds them
/// through the same `PointFilter`, `CoverageTracer` and store as real
/// recording, so what it exercises is the real code.
public enum SyntheticWalk {
    public struct Configuration: Sendable {
        /// Seconds between fixes. 1 Hz matches what iOS gives while moving.
        public var interval: TimeInterval = 1
        /// Metres of positional noise. Deterministic for a given seed.
        public var jitter: Double = 1.5
        /// Seed for the jitter, so a preset regenerates identically.
        public var seed: UInt64 = 0x5EED

        public init(interval: TimeInterval = 1, jitter: Double = 1.5, seed: UInt64 = 0x5EED) {
            self.interval = interval
            self.jitter = jitter
            self.seed = seed
        }

        /// Fixes spaced by distance rather than time, for generating long
        /// histories without a million rows. `metres` must stay well inside
        /// `CoverageTracer.maxJump` (500 m) or the trace breaks.
        public static func spaced(every metres: Double, mode: TravelMode, seed: UInt64 = 0x5EED) -> Configuration {
            Configuration(interval: max(1, metres / mode.metresPerSecond), jitter: 1.5, seed: seed)
        }
    }

    /// Fixes along `path`, starting at `start`, moving at `mode`'s speed.
    ///
    /// Returns an empty array for an empty path, and a single fix for a path
    /// with no length (a tap rather than a drawn line).
    public static func samples(along path: [GeoCoordinate],
                               mode: TravelMode,
                               startingAt start: Date,
                               configuration: Configuration = .init()) -> [LocationSample] {
        let cleaned = path.filter { $0.latitude.isFinite && $0.longitude.isFinite }
        guard let first = cleaned.first else { return [] }

        let startTime = start.timeIntervalSince1970
        let length = Geo.pathLength(cleaned)
        guard length > 0 else {
            return [LocationSample(timestamp: startTime,
                                   latitude: first.latitude, longitude: first.longitude,
                                   horizontalAccuracy: mode.horizontalAccuracy,
                                   speed: 0, course: -1)]
        }

        let interval = max(0.5, configuration.interval)  // PointFilter drops anything closer together
        let step = mode.metresPerSecond * interval
        var noise = SplitMix64(seed: configuration.seed)
        var samples: [LocationSample] = []
        samples.reserveCapacity(Int(length / step) + 2)

        var travelled = 0.0
        var index = 0
        while travelled <= length {
            if let (point, bearing) = Geo.point(along: cleaned, metres: travelled) {
                let jittered = configuration.jitter > 0
                    ? Geo.destination(from: point,
                                      metres: noise.nextDouble(in: 0...configuration.jitter),
                                      bearing: noise.nextDouble(in: 0...360))
                    : point
                samples.append(LocationSample(timestamp: startTime + Double(index) * interval,
                                              latitude: jittered.latitude,
                                              longitude: jittered.longitude,
                                              horizontalAccuracy: mode.horizontalAccuracy,
                                              speed: mode.metresPerSecond,
                                              course: bearing))
            }
            travelled += step
            index += 1
        }

        // Always finish on the last point drawn, so the path is fully covered.
        if let last = cleaned.last, let final = samples.last,
           Geo.distance(final.coordinate, last) > 1 {
            samples.append(LocationSample(timestamp: startTime + Double(index) * interval,
                                          latitude: last.latitude, longitude: last.longitude,
                                          horizontalAccuracy: mode.horizontalAccuracy,
                                          speed: mode.metresPerSecond,
                                          course: final.course))
        }
        return samples
    }

    /// How long an outing along `path` takes at `mode`'s speed, in seconds.
    public static func duration(of path: [GeoCoordinate], mode: TravelMode) -> TimeInterval {
        Geo.pathLength(path) / mode.metresPerSecond
    }
}

/// Small, fast, reproducible PRNG. Test data must regenerate identically on
/// every machine, which `SystemRandomNumberGenerator` cannot promise.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        state = seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    public mutating func nextDouble(in range: ClosedRange<Double>) -> Double {
        let unit = Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0)  // 2^53
        return range.lowerBound + unit * (range.upperBound - range.lowerBound)
    }

    public mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        guard range.lowerBound < range.upperBound else { return range.lowerBound }
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(next() % span)
    }

    /// A normal deviate, mean nought and deviation one, by Box–Muller.
    public mutating func nextGaussian() -> Double {
        let u = max(1e-12, nextDouble(in: 0...1))
        let v = nextDouble(in: 0...1)
        return (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
    }
}
#endif

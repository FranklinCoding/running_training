import Foundation

/// Decides which of the fixes that arrive are worth writing down.
///
/// The phone is now asked for every fix it has — `kCLDistanceFilterNone` —
/// because a distance filter means Core Location has nothing to deliver
/// while you stand still, and an app with nothing to deliver gets
/// suspended. That is the opposite of what recording needs. So the
/// thinning that the distance filter used to do happens here instead,
/// after `TrackingPolicy` has seen every fix and after `PointFilter` has
/// thrown out the vague ones.
///
/// The distances are the ones the distance filter used, so what ends up
/// stored is the same as before: about one point every few seconds while
/// walking, and nothing at all while standing still.
public struct FixThinner: Sendable {
    public struct Configuration: Sendable {
        /// Walking, running, cycling.
        public var onFoot: Double = 5
        /// In a vehicle, where five metres is three times a second.
        public var vehicle: Double = 20
        /// However slowly you are moving, keep a fix this often, so a very
        /// slow walk is still a line rather than two points an hour apart.
        public var keepEvery: Double = 60

        public init() {}

        public func distance(for profile: LocationProfile) -> Double {
            switch profile {
            case .onFoot: return onFoot
            case .vehicle: return vehicle
            }
        }
    }

    public var configuration: Configuration
    public private(set) var lastKept: LocationSample?

    public init(configuration: Configuration = .init()) {
        self.configuration = configuration
    }

    public mutating func keep(_ sample: LocationSample, profile: LocationProfile) -> Bool {
        guard let last = lastKept else {
            lastKept = sample
            return true
        }
        let far = Geo.distance(last.coordinate, sample.coordinate) >= configuration.distance(for: profile)
        let old = sample.timestamp - last.timestamp >= configuration.keepEvery
        guard far || old else { return false }
        lastKept = sample
        return true
    }

    /// The trace is about to be broken, so the next fix starts a new line
    /// and must be kept whatever its distance from the last one.
    public mutating func reset() {
        lastKept = nil
    }
}

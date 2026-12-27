import Foundation

/// Drops fixes that are too vague or physically impossible before they're stored.
public struct PointFilter: Sendable {
    public struct Configuration: Sendable {
        /// Fixes worse than this are discarded outright.
        public var maxHorizontalAccuracy: Double = 50
        /// About 250 km/h. Nothing in a city moves faster, so faster jumps are GPS glitches.
        public var maxSpeed: Double = 70
        /// Duplicate or out-of-order fixes closer together than this are dropped.
        public var minInterval: Double = 0.5

        public init() {}
    }

    public var configuration: Configuration
    public private(set) var lastAccepted: LocationSample?

    public init(configuration: Configuration = .init()) {
        self.configuration = configuration
    }

    /// Why a fix was kept or thrown away, so the log can say which of the
    /// phone's troubles a gap in a walk came from.
    public enum Verdict: String, Sendable, CaseIterable {
        case kept
        /// Accuracy missing, negative, or worse than `maxHorizontalAccuracy`.
        case vague
        /// Same instant as the last one, or stamped before it.
        case tooSoon
        /// Further than anything in a city can travel in the time.
        case teleport
    }

    public mutating func accept(_ sample: LocationSample) -> Bool {
        judge(sample) == .kept
    }

    /// `accept`, with the reason. Same decision, same state.
    public mutating func judge(_ sample: LocationSample) -> Verdict {
        guard sample.horizontalAccuracy >= 0,
              sample.horizontalAccuracy <= configuration.maxHorizontalAccuracy else { return .vague }
        if let last = lastAccepted {
            let dt = sample.timestamp - last.timestamp
            guard dt >= configuration.minInterval else { return .tooSoon }
            // Give both fixes the benefit of their error radius before calling it a teleport.
            let slack = last.horizontalAccuracy + sample.horizontalAccuracy
            let distance = Geo.distance(last.coordinate, sample.coordinate)
            if max(0, distance - slack) / dt > configuration.maxSpeed { return .teleport }
        }
        lastAccepted = sample
        return .kept
    }

    public mutating func reset() {
        lastAccepted = nil
    }
}

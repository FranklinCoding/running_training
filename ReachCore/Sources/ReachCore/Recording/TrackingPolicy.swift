import Foundation

/// What Core Motion thinks you're doing, reduced to the cases Reach cares about.
public enum MotionKind: String, Codable, Sendable, CaseIterable {
    case stationary, walking, running, cycling, automotive, unknown

    /// `CMMotionActivity` can set several flags at once (automotive + stationary
    /// at a red light). The most specific kind of movement wins.
    public static func classify(stationary: Bool, walking: Bool, running: Bool,
                                cycling: Bool, automotive: Bool) -> MotionKind {
        if automotive { return .automotive }
        if cycling { return .cycling }
        if running { return .running }
        if walking { return .walking }
        if stationary { return .stationary }
        return .unknown
    }

    public var isMoving: Bool {
        switch self {
        case .walking, .running, .cycling, .automotive: return true
        case .stationary, .unknown: return false
        }
    }

    /// Travelling, but not under your own feet. The map is a record of
    /// where somebody walked, so these cover ground without earning it.
    public var isRiding: Bool {
        switch self {
        case .cycling, .automotive: return true
        case .walking, .running, .stationary, .unknown: return false
        }
    }
}

/// How the continuous location updates are tuned.
public enum LocationProfile: String, Codable, Sendable {
    /// Walking, running, cycling.
    case onFoot
    /// In a vehicle, where ten metres is plenty.
    case vehicle
}

/// How hard to make the phone work for a fix.
///
/// Not an implementation detail: it is the whole battery story. `best`
/// powers the GPS chip; a hundred metres is answered from Wi-Fi and cell
/// towers for a fraction of the energy, and — this is the part that
/// matters — the updates keep arriving, so the app is never suspended and
/// never has to be started from the background again.
public enum LocationAccuracy: Equatable, Sendable {
    /// The best the phone can do. What a painted street is drawn from.
    case best
    /// A figure in metres: 10 in a vehicle, 100 while resting. Three
    /// kilometres exists only as a test option — the iOS 16.4 reports
    /// advise 100 m or better for staying alive, so it is not a default.
    case metres(Double)
}

public enum TrackingMode: Equatable, Sendable {
    /// Recording is switched off.
    case off
    /// Full accuracy, painting a path.
    case moving
    /// Updates still running, at reduced accuracy.
    ///
    /// This is the state that did not exist before, and its absence is why
    /// walks were lost. The choice used to be GPS at full power or GPS off
    /// — and GPS off cannot be recovered from without starting updates
    /// from the background, which is the unreliable thing. Resting keeps
    /// the app alive and cheap, and coming back is a property change.
    case resting(anchor: GeoCoordinate?)
    /// GPS off. Waiting for a geofence exit, visit departure or
    /// significant location change. The anchor is nil if we never got a fix.
    case stationary(anchor: GeoCoordinate?)
}

public enum TrackingEvent: Sendable {
    case start(at: Double)
    case stop
    case location(LocationSample)
    case motion(MotionKind, confident: Bool, at: Double)
    /// Periodic check, so a rest is noticed even when no fixes arrive.
    case tick(at: Double)
    case geofenceExit(at: Double)
    case visitDeparture(at: Double)
    case significantChange(LocationSample)
    /// The answer to `.confirmStillness`: what Core Motion's stored history
    /// says about the last few minutes. `moved` false means it really has
    /// been still, so GPS can go off.
    case stillnessChecked(moved: Bool, at: Double)
}

public enum TrackingAction: Equatable, Sendable {
    case startContinuousUpdates(LocationProfile)
    /// Stop and start again. Core Location has gone quiet while we believe
    /// we are still moving, which on a real phone means the app was
    /// suspended or the updates were quietly dropped. Distinct from
    /// `startContinuousUpdates` so it can be logged as the symptom it is.
    case restartContinuousUpdates(LocationProfile)
    case stopContinuousUpdates
    /// Change how hard the phone works without interrupting the updates.
    case setAccuracy(LocationAccuracy)
    /// Ask Core Motion's stored history whether the last few minutes really
    /// were still, before switching GPS off on the strength of silence.
    case confirmStillness
    case setGeofence(center: GeoCoordinate, radius: Double)
    case clearGeofence
    /// Don't join the next recorded fix to the previous one.
    case breakTrace
    /// The trace breaks, but somebody has started walking again after a
    /// rest, so whatever was held during that rest may be used to join the
    /// two halves. Only ever emitted when a walk resumes: going to sleep,
    /// starting a drive and switching recording off all break the trace
    /// outright, because in none of those cases is there a second half to
    /// join to.
    case joinAcrossRest
}

/// The battery-saving state machine behind recording, kept free of
/// CoreLocation so it can be unit-tested.
///
/// Three states while recording, not two. Moving is full accuracy. After a
/// few minutes with no sign of going anywhere it **rests**: updates still
/// running, accuracy reduced, app still alive. Only after half an hour of
/// that — and only with real evidence of stillness, never on silence alone
/// — does it switch GPS off and hand over to the geofence, visit and
/// significant-change wakeups.
///
/// Silence is never evidence of standing still. With no distance filter
/// the phone sends a fix about every second whether you move or not, so no
/// fixes means the updates have stopped, which is a fault to recover from
/// rather than a conclusion to draw.
public struct TrackingPolicy: Sendable {
    public struct Configuration: Sendable {
        public var dwellRadius: Double = 40
        /// Still this long: reduce accuracy, keep the updates running.
        public var restDuration: Double = 180
        /// Still this long: switch GPS off and wait to be woken.
        ///
        /// Ninety minutes rather than thirty. Thirty is long enough to
        /// cover a coffee and nothing more: an evening in one place puts
        /// GPS off well before the walk home, and the geofence and the
        /// visit monitor then have to catch a walk that may be only two or
        /// three blocks — which the field report shows they did not. The
        /// cost of waiting is now known to be small: a measured 1% of
        /// battery over two and a half hours in the background, so another
        /// hour of resting is worth a short walk recorded.
        public var sleepDuration: Double = 5400
        /// Silence longer than this, while we think we are moving, is a
        /// fault rather than a quiet moment.
        public var stallTimeout: Double = 45
        /// Each unanswered kick waits longer than the last, up to this. A
        /// forty minute tunnel is not worth 50 restarts.
        public var maxStallInterval: Double = 480
        /// Only used when Core Motion cannot be asked. With no way to tell
        /// movement from stillness, silence this long has to be allowed to
        /// end a walk or the phone would search indoors all night.
        public var noFixTimeout: Double = 360
        /// How far from the anchor the geofence sits.
        ///
        /// A hundred metres rather than a hundred and fifty, so a walk of
        /// two or three blocks crosses it. The tradeoff is real and runs
        /// both ways: iOS does not promise much better than a hundred
        /// metres on a region, so a tighter circle is crossed by GPS
        /// wander as well as by walking, and each false crossing turns
        /// full accuracy on for a few minutes. Below about a hundred
        /// metres that noise starts to cost more battery than the rest
        /// was saving, which is why this does not go lower. A false wake
        /// costs minutes of GPS; a missed one costs the walk.
        public var geofenceRadius: Double = 100
        /// A significant-change fix closer than this to the anchor is just noise.
        public var wakeDistance: Double = 250
        /// Whether Core Motion can be asked at all: the hardware is there
        /// and permission was given. False means no activity updates and
        /// no history, so the timeouts have to stand in. Set from the real
        /// state by the recorder, and updated when permission changes —
        /// it defaulted to true and was never set, so a phone with Motion
        /// & Fitness switched off was treated as one that simply had
        /// nothing to report.
        public var motionAvailable: Bool = true
        /// How many fixes in a row must agree that you have left before
        /// resting gives way to full GPS. One is not enough: indoors, a
        /// hundred-metre fix wanders by more than that all night.
        public var fixesToLeave: Int = 3
        /// A fix only counts as "somewhere else" if it is further away
        /// than its own error allows for.
        public var leavingMargin: Double = 25

        public var walkingAccuracy: LocationAccuracy = .best
        public var vehicleAccuracy: LocationAccuracy = .metres(10)
        public var restingAccuracy: LocationAccuracy = .metres(100)

        public init() {}

        public func accuracy(for profile: LocationProfile) -> LocationAccuracy {
            switch profile {
            case .onFoot: return walkingAccuracy
            case .vehicle: return vehicleAccuracy
            }
        }
    }

    public private(set) var configuration: Configuration
    public private(set) var mode: TrackingMode = .off
    public private(set) var profile: LocationProfile = .onFoot
    public private(set) var accuracy: LocationAccuracy = .best
    /// Moving, but nothing is arriving. The map says so rather than
    /// claiming to be recording a walk it is not recording.
    public private(set) var isStalled = false
    /// How many times the updates have been kicked since they last worked.
    public private(set) var restarts = 0
    /// What Core Motion last said, with confidence. **Latched**: it holds
    /// until a different confident activity arrives, because Core Motion
    /// reports changes, not a heartbeat. A steady walk can be one event,
    /// and expiring it after a minute is what let three minutes of silence
    /// switch GPS off in the middle of a walk.
    public private(set) var activity: MotionKind = .unknown
    public private(set) var activitySince: Double = 0

    private var dwellStart: LocationSample?
    private var movingSince: Double = 0
    private var lastAnchor: GeoCoordinate?
    /// When a fix last arrived, as opposed to when one was last worth
    /// keeping. Silence is the symptom we are watching for.
    private var lastFixAt: Double?
    /// When we last had any evidence of going somewhere.
    private var movedAt: Double = 0
    private var lastKickAt: Double = -.greatestFiniteMagnitude
    private var stallInterval: Double
    private var awaitingStillness = false
    /// Fixes in a row, while resting, that put us away from the anchor.
    private var leavingFor = 0

    public init(configuration: Configuration = .init()) {
        self.configuration = configuration
        self.stallInterval = configuration.stallTimeout
        self.accuracy = configuration.walkingAccuracy
    }

    /// Core Motion's availability can change while the app runs — the
    /// permission is in Settings and people change it.
    public mutating func motionBecame(available: Bool) {
        configuration.motionAvailable = available
    }

    /// How long to rest before switching GPS off, changed mid-run so the
    /// three settings can be compared on real walks.
    public mutating func useRestBeforeSleeping(_ seconds: Double) {
        configuration.sleepDuration = seconds
    }

    /// Change how hard the phone works for a walk, mid-walk. Debug only in
    /// practice: it is how the accuracies are compared on a real pavement,
    /// which is the only place the comparison means anything.
    public mutating func useWalkingAccuracy(_ wanted: LocationAccuracy) -> [TrackingAction] {
        configuration.walkingAccuracy = wanted
        guard mode == .moving, profile == .onFoot, accuracy != wanted else { return [] }
        accuracy = wanted
        return [.setAccuracy(wanted)]
    }

    /// Whether the latched activity says you are going somewhere.
    public var motionSaysMoving: Bool {
        configuration.motionAvailable && activity.isMoving
    }

    public mutating func handle(_ event: TrackingEvent) -> [TrackingAction] {
        switch event {
        case .start(let time):
            guard mode == .off else { return [] }
            // Always start by moving: a few minutes of GPS settles where we are.
            // Clear any geofence left over from before the app was relaunched.
            return enterMoving(at: time)

        case .stop:
            guard mode != .off else { return [] }
            mode = .off
            dwellStart = nil
            awaitingStillness = false
            return [.stopContinuousUpdates, .clearGeofence, .breakTrace]

        case .location(let sample):
            return received(sample)

        case .tick(let time):
            switch mode {
            case .moving, .resting: return evaluate(now: time)
            case .off, .stationary: return []
            }

        case let .motion(kind, confident, time):
            return motionChanged(kind, confident: confident, at: time)

        case .geofenceExit(let time), .visitDeparture(let time):
            switch mode {
            case .stationary, .resting: return enterMoving(at: time)
            case .off, .moving: return []
            }

        case .significantChange(let sample):
            guard case .stationary(let anchor) = mode else { return [] }
            if let anchor, Geo.distance(anchor, sample.coordinate) <= configuration.wakeDistance { return [] }
            return enterMoving(at: sample.timestamp)

        case let .stillnessChecked(moved, time):
            guard awaitingStillness, case .resting(let anchor) = mode else { return [] }
            awaitingStillness = false
            // Core Motion remembers walking in the last stretch, so the
            // silence was never stillness. Treat it as a stall.
            guard !moved else {
                movedAt = time
                return enterMoving(at: time)
            }
            return enterStationary(at: anchor)
        }
    }

    // MARK: Fixes

    private mutating func received(_ sample: LocationSample) -> [TrackingAction] {
        switch mode {
        case .off, .stationary:
            return []
        case .moving, .resting:
            break
        }
        // Queued fixes can arrive stamped in the past; what matters is
        // that something arrived, so never move this clock backwards.
        lastFixAt = max(lastFixAt ?? sample.timestamp, sample.timestamp)
        isStalled = false
        restarts = 0
        stallInterval = configuration.stallTimeout
        lastKickAt = -.greatestFiniteMagnitude

        // Resting on silence, and a fix just arrived: the updates are back,
        // so go straight to full accuracy. This is the street-level
        // recovery after a tunnel, and it must not wait for a timer.
        if case .resting(let anchor) = mode {
            // Leaving has to be shown, not merely suggested. While resting
            // the fixes are good to a hundred metres, and indoors they
            // wander: a single fix fifty metres off is the commonest thing
            // a phone on a bedside table does all night, and acting on one
            // would turn full GPS on until morning.
            guard let anchor else {
                // No anchor at all, so there is nothing to be away from.
                // One good fix is all there is to go on.
                guard sample.horizontalAccuracy <= configuration.dwellRadius else { return [] }
                movedAt = sample.timestamp
                var actions = enterMoving(at: sample.timestamp)
                actions.append(.joinAcrossRest)
                return actions
            }
            let away = Geo.distance(anchor, sample.coordinate)
            // Further off than the fix's own error can account for.
            let convincing = away > configuration.dwellRadius
                + max(0, sample.horizontalAccuracy)
                + configuration.leavingMargin
            leavingFor = convincing ? leavingFor + 1 : 0
            guard leavingFor >= configuration.fixesToLeave else { return [] }
            movedAt = sample.timestamp
            var actions = enterMoving(at: sample.timestamp)
            actions.append(.joinAcrossRest)
            return actions
        }

        updateDwell(with: sample)
        return evaluate(now: sample.timestamp)
    }

    private mutating func updateDwell(with sample: LocationSample) {
        // A vague indoor fix is still "here"; cap it so a 1 km cell-tower fix isn't.
        let radius = max(configuration.dwellRadius, min(sample.horizontalAccuracy, 100))
        guard let start = dwellStart else {
            dwellStart = sample
            movedAt = sample.timestamp
            return
        }
        guard Geo.distance(start.coordinate, sample.coordinate) > radius else { return }
        dwellStart = sample
        movedAt = sample.timestamp
    }

    // MARK: Motion

    private mutating func motionChanged(_ kind: MotionKind, confident: Bool, at time: Double) -> [TrackingAction] {
        guard confident else { return [] }
        // Latched: only a different confident reading replaces it.
        if kind != activity {
            activity = kind
            activitySince = time
        }
        guard kind.isMoving else { return [] }
        movedAt = max(movedAt, time)

        switch mode {
        case .off, .stationary:
            guard case .stationary = mode else { return [] }
            profile = kind == .automotive ? .vehicle : .onFoot
            return enterMoving(at: time)
        case .resting:
            // Moving again, so stop resting at once rather than wait for a fix.
            profile = kind == .automotive ? .vehicle : .onFoot
            var actions = enterMoving(at: time)
            // Only a walk has a second half worth joining to. A rest that
            // ends with a car door is two separate things either side of a
            // drive, and the fixes held during the rest belong to neither.
            actions.append(kind.isRiding ? .breakTrace : .joinAcrossRest)
            return actions
        case .moving:
            let wanted: LocationProfile = kind == .automotive ? .vehicle : .onFoot
            guard wanted != profile else { return [] }
            profile = wanted
            accuracy = configuration.accuracy(for: wanted)
            return [.setAccuracy(accuracy), .startContinuousUpdates(wanted)]
        }
    }

    // MARK: The three states

    private mutating func evaluate(now: Double) -> [TrackingAction] {
        let silence = now - (lastFixAt ?? movingSince)
        isStalled = mode == .moving && silence >= configuration.stallTimeout

        // Core Motion saying you are moving outranks everything here. The
        // silence is the phone's fault, not yours: keep full accuracy, keep
        // asking, and never switch GPS off.
        if motionSaysMoving {
            guard case .moving = mode else { return enterMoving(at: now) }
            return isStalled ? kick(at: now) : []
        }

        let still = now - max(movedAt, movingSince)

        switch mode {
        case .moving:
            // Fixes arriving and going nowhere, or nothing arriving at all:
            // either way there is no path being painted, so stop paying for
            // one. Resting is not a conclusion about you, only about what
            // the GPS chip is currently worth.
            if still >= configuration.restDuration || silence >= configuration.restDuration {
                return enterResting(at: now)
            }
            return isStalled ? kick(at: now) : []

        case .resting:
            if still >= configuration.sleepDuration { return trySleeping(at: now) }
            // Still backing off while nothing arrives, just far more slowly.
            return silence >= stallInterval ? kick(at: now) : []

        case .off, .stationary:
            return []
        }
    }

    /// GPS off is a bigger claim than reduced accuracy, so it needs
    /// evidence. Ask Core Motion what the last stretch really was.
    private mutating func trySleeping(at now: Double) -> [TrackingAction] {
        guard case .resting(let anchor) = mode else { return [] }
        guard configuration.motionAvailable else {
            // Nothing to ask. Fall back to the old timeout.
            guard now - (lastFixAt ?? movingSince) >= configuration.noFixTimeout
                || dwellStart != nil else { return [] }
            return enterStationary(at: anchor)
        }
        // Core Motion is sure you are standing still: that is evidence, and
        // no round trip is needed.
        if activity == .stationary { return enterStationary(at: anchor) }
        guard !awaitingStillness else { return [] }
        awaitingStillness = true
        return [.confirmStillness]
    }

    /// Ask for the updates again, backing off each time so a long tunnel
    /// costs a handful of restarts rather than one every forty-five seconds.
    private mutating func kick(at now: Double) -> [TrackingAction] {
        guard now - lastKickAt >= stallInterval else { return [] }
        lastKickAt = now
        restarts += 1
        stallInterval = min(stallInterval * 2, configuration.maxStallInterval)
        return [.restartContinuousUpdates(profile)]
    }

    private mutating func enterMoving(at time: Double) -> [TrackingAction] {
        let wasResting: Bool
        if case .resting = mode { wasResting = true } else { wasResting = false }
        mode = .moving
        movingSince = time
        movedAt = time
        dwellStart = nil
        lastFixAt = nil
        lastKickAt = -.greatestFiniteMagnitude
        stallInterval = configuration.stallTimeout
        isStalled = false
        restarts = 0
        awaitingStillness = false
        leavingFor = 0
        accuracy = configuration.accuracy(for: profile)
        // Resting never stopped the updates, so they do not need starting
        // again — but the accuracy does need putting back.
        guard !wasResting else { return [.setAccuracy(accuracy)] }
        return [.clearGeofence, .startContinuousUpdates(profile)]
    }

    private mutating func enterResting(at now: Double) -> [TrackingAction] {
        let anchor = dwellStart?.coordinate ?? lastAnchor
        mode = .resting(anchor: anchor)
        lastAnchor = anchor
        isStalled = false
        leavingFor = 0
        accuracy = configuration.restingAccuracy
        stallInterval = configuration.stallTimeout
        lastKickAt = -.greatestFiniteMagnitude
        // The trace breaks here: whatever comes next is a new line, not a
        // continuation across however long this rest turns out to be.
        return [.setAccuracy(accuracy), .breakTrace]
    }

    private mutating func enterStationary(at anchor: GeoCoordinate?) -> [TrackingAction] {
        mode = .stationary(anchor: anchor)
        dwellStart = nil
        lastAnchor = anchor
        isStalled = false
        awaitingStillness = false
        var actions: [TrackingAction] = [.stopContinuousUpdates, .breakTrace]
        if let anchor {
            actions.append(.setGeofence(center: anchor, radius: configuration.geofenceRadius))
        }
        return actions
    }
}

import CoreLocation
import Observation
import ReachCore
import UIKit

/// Runs background recording: owns CLLocationManager, feeds events into
/// `TrackingPolicy` and carries out the actions it returns.
///
/// Continuous updates use CLLocationManager's standard service rather than
/// iOS 17's `CLLocationUpdate.liveUpdates`. With Always permission the standard
/// service can be restarted from a background wakeup (geofence exit, visit,
/// significant change) and lets us set accuracy and distance filter per mode.
/// Swapping in `liveUpdates` later only touches `perform(_:)`.
///
/// Three things keep it running once the screen is off, and they are there
/// because without them it stopped:
///
/// - **No distance filter while moving.** A filter means Core Location has
///   nothing to deliver until you have moved five metres, and an app with
///   nothing to deliver is an app iOS can suspend. Every fix is asked for
///   and the thinning happens in `FixThinner` instead, so what is stored
///   is unchanged.
/// - **The background location indicator, while moving.** Reports since
///   iOS 16.4 are that hiding it costs you the background. It is also the
///   honest thing to show: the app is using location with the screen off.
/// - **A `CLBackgroundActivitySession`.** Apple's documented way to say
///   that background location use is deliberate. It is created whenever
///   updates start — including when iOS relaunches the app into the
///   background for a location event — and ended when they stop.
@Observable
@MainActor
final class LocationRecorder: NSObject {
    private static let enabledKey = "recordingEnabled"
    private static let tickInterval: TimeInterval = 30
    /// How often the log says, in as many words, that the app is still
    /// running. A gap in these is a gap in the app's life.
    private static let heartbeatInterval: TimeInterval = 300
    /// How much of a rest is held in memory against walking resuming.
    private static let holdRestingFor: TimeInterval = 15 * 60
    /// At most one bridging fix this often.
    private static let bridgeEvery: TimeInterval = 30
    /// And only fixes at least this good.
    private static let bridgeAccuracy: Double = 30
    /// How far a held fix may sit from where the rest actually was.
    private static let bridgeSpread: Double = 25

    private(set) var isEnabled: Bool
    private(set) var isRunning = false
    private(set) var mode: TrackingMode = .off
    private(set) var profile: LocationProfile = .onFoot
    private(set) var lastSample: LocationSample?
    private(set) var lastMotion: MotionKind = .unknown
    /// What to tell the person on the map. `recording` is not the same as
    /// `isRunning`: recording can be switched on and getting nothing.
    private(set) var health: RecordingHealth = .off

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private let motion = MotionMonitor()
    @ObservationIgnored private let geofence = GeofenceWatcher()
    @ObservationIgnored private let store: RecordingStore
    @ObservationIgnored private let coverage: CoverageModel
    @ObservationIgnored private var policy = {
        var configuration = TrackingPolicy.Configuration()
        // Told the truth from the start. The policy leans on Core Motion
        // to decide whether silence means standing still, and if it
        // believes Core Motion is there when it is not, it waits for an
        // answer that never comes instead of falling back to the timeout.
        configuration.motionAvailable = MotionMonitor.isUsable
        return TrackingPolicy(configuration: configuration)
    }()
    @ObservationIgnored private var filter = PointFilter()
    @ObservationIgnored private var thinner = FixThinner()
    @ObservationIgnored private var tracer = CoverageTracer()
    @ObservationIgnored private var tickTimer: Timer?
    @ObservationIgnored private var lastHeartbeat = Date.distantPast
    @ObservationIgnored private var restingHeld: [LocationSample] = []
    @ObservationIgnored let life = LifeSigns()
    /// Set once the services are built; the recorder is made first.
    @ObservationIgnored weak var history: ActivityHistory?
    @ObservationIgnored private var exits: ExitReasons?
    /// Apple's declaration that background location use is deliberate.
    /// Held for as long as updates are running, and no longer.
    @ObservationIgnored private var session: CLBackgroundActivitySession?
    @ObservationIgnored private var tally = FixTally()
    @ObservationIgnored private var lastFixArrived: Date?
    @ObservationIgnored private var lastTallyLog = Date()
    @ObservationIgnored private var trial = FieldTrial()

    /// A gap longer than this, while moving, goes in the log. Short enough
    /// to catch the start of a stall, long enough not to fill the log with
    /// the ordinary second-to-second jitter of GPS.
    private static let gapWorthLogging: TimeInterval = 30
    private static let tallyInterval: TimeInterval = 300

    init(store: RecordingStore, coverage: CoverageModel) {
        self.store = store
        self.coverage = coverage
        isEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        super.init()
        manager.delegate = self
        UIDevice.current.isBatteryMonitoringEnabled = true
        watchAppState()
    }

    /// Going to the background and coming back are the moments recording
    /// has been breaking at, so they are worth a line each.
    private func watchAppState() {
        let notices: [(Notification.Name, String)] = [
            (UIApplication.didEnterBackgroundNotification, "Went to the background"),
            (UIApplication.willEnterForegroundNotification, "Came to the foreground"),
        ]
        for (name, message) in notices {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isRunning else { return }
                    // Coming back is when a permission change from Settings
                    // becomes visible, because changing it sent us away.
                    self.checkMotionAvailability()
                    self.life.mark(mode: self.describeState())
                    // Going away is the last chance to write: whatever is
                    // in hand now is what is lost if iOS never schedules
                    // this app again.
                    self.store.flush()
                    self.log("app", "\(message) — \(self.describeState())",
                             important: true)
                }
            }
        }
    }

    // MARK: Control

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        if enabled { startIfAuthorized() } else { stop() }
    }

    /// Starts recording if it's switched on and location permission allows.
    /// Safe to call repeatedly (launch, foreground, permission changes).
    func startIfAuthorized() {
        let status = manager.authorizationStatus
        guard isEnabled, status == .authorizedAlways || status == .authorizedWhenInUse else { return }
        if isRunning {
            startWakeupServicesIfAlways()
            return
        }
        isRunning = true
        manager.allowsBackgroundLocationUpdates = true
        manager.pausesLocationUpdatesAutomatically = false  // TrackingPolicy decides when to pause
        // Shown while updates run. Hiding it is reported to cost the
        // background from iOS 16.4 on, and it is what the person is owed
        // anyway: the app is using their location with the screen off.
        manager.showsBackgroundLocationIndicator = true
        startWakeupServicesIfAlways()
        geofence.start { [weak self] date in
            self?.log("geofence", "Left the stationary area")
            self?.handle(.geofenceExit(at: date.timeIntervalSince1970))
        }
        motion.start { [weak self] kind, confident, date in
            guard let self else { return }
            lastMotion = kind
            // Written down as it happens, as well as acted on. iOS keeps
            // its own copy for about a week; this one has to last as long
            // as the fixes do, because the map is rebuilt from them and a
            // rebuild with no activity history cannot tell a drive from a
            // walk.
            history?.note(kind, confident: confident, at: date)
            handle(.motion(kind, confident: confident, at: date.timeIntervalSince1970))
            // Core Motion stamps its events when the activity began, which
            // can be minutes ago, so the policy gets the time of day as
            // well. Waking for motion is often the only chance to notice
            // that the fixes stopped.
            if confident, kind.isMoving {
                handle(.tick(at: Date().timeIntervalSince1970))
            }
        }
        // Starting while the app is already in the background means iOS
        // relaunched us for a location event rather than the person opening
        // the app. That is the case that has been failing, so name it.
        let relaunched = UIApplication.shared.applicationState == .background
        log("start", (relaunched ? "Relaunched in the background. " : "")
            + (status == .authorizedAlways ? "Recording with Always permission"
                                           : "Recording while the app is in use only")
            + " — \(describeState())")
        trial.restart(battery: UIDevice.current.batteryLevel)
        handle(.start(at: Date().timeIntervalSince1970))
    }

    func stop() {
        guard isRunning else { return }
        reportTrial("switched off")
        handle(.stop)
        manager.stopMonitoringVisits()
        manager.stopMonitoringSignificantLocationChanges()
        session?.invalidate()
        session = nil
        manager.showsBackgroundLocationIndicator = false
        motion.stop()
        isRunning = false
        health = .off
        log("stop", "Recording switched off", important: true)
        store.flush()
    }

    func flush() {
        store.flush()
    }

    /// The fixes recorded but not yet written down, so the map can show
    /// the last few seconds of a walk without changing what is stored.
    var unsaved: [LocationSample] { store.unsaved }

    func log(_ kind: String, _ message: String, important: Bool = false) {
        let level = UIDevice.current.batteryLevel
        store.log(kind, message, battery: level < 0 ? nil : Double(level),
                  important: important)
    }

    /// Visits and significant changes are what wake a suspended or terminated
    /// app. They need Always permission.
    private func startWakeupServicesIfAlways() {
        guard manager.authorizationStatus == .authorizedAlways else { return }
        manager.startMonitoringVisits()
        manager.startMonitoringSignificantLocationChanges()
    }

    // MARK: Policy

    private func handle(_ event: TrackingEvent) {
        let before = policy.mode
        for action in policy.handle(event) {
            perform(action)
        }
        mode = policy.mode
        profile = policy.profile
        refreshHealth()
        guard policy.mode != before else { return }
        switch policy.mode {
        case .moving:
            // The gap clock starts here. Measured from before, the first
            // fix after a night parked reads as an eight hour gap in a walk.
            lastFixArrived = nil
            log("moving", "Full accuracy (\(policy.profile.rawValue))")
        case .resting:
            reportTallyIfDue(force: true)
            log("resting", "Nothing moving — reduced accuracy, updates still running")
            store.flush()
        case .stationary(let anchor):
            reportTallyIfDue(force: true)
            log("stationary", anchor == nil ? "GPS off, no fix found" : "GPS off, waiting to leave")
            store.flush()
        case .off:
            reportTallyIfDue(force: true)
        }
    }

    private func refreshHealth() {
        let now: RecordingHealth
        switch policy.mode {
        case .off:
            now = .off
        case .moving:
            now = policy.isStalled ? .stalled : .recording
        case .resting, .stationary:
            now = .waiting
        }
        guard now != health else { return }
        if now == .stalled {
            log("stalled", "Recording, but no fixes are arriving — \(describeState())",
                important: true)
        } else if health == .stalled {
            log("recovered", "Fixes are arriving again")
        }
        health = now
    }

    /// Permission, accuracy and the app's own state, in one short phrase.
    /// Reduced accuracy explains a bad walk on its own, so it is worth
    /// having in the log next to every start and every stall.
    private func describeState() -> String {
        let permission: String
        switch manager.authorizationStatus {
        case .authorizedAlways: permission = "Always"
        case .authorizedWhenInUse: permission = "When in use"
        case .denied: permission = "Denied"
        case .restricted: permission = "Restricted"
        case .notDetermined: permission = "Not asked"
        @unknown default: permission = "Unknown"
        }
        let accuracy = manager.accuracyAuthorization == .fullAccuracy ? "full accuracy" : "REDUCED accuracy"
        let state: String
        switch UIApplication.shared.applicationState {
        case .active: state = "foreground"
        case .inactive: state = "inactive"
        case .background: state = "background"
        @unknown default: state = "unknown"
        }
        return "\(permission), \(accuracy), \(state)"
    }

    private func perform(_ action: TrackingAction) {
        switch action {
        case .startContinuousUpdates(let profile):
            beginUpdates(profile)
        case .restartContinuousUpdates(let profile):
            // Core Location has gone quiet while we are still moving. Stop
            // and start again: on a real phone that is what brings the
            // updates back, and it costs one line in the log if it does not.
            log("stall", "No fixes for \(Int(policy.configuration.stallTimeout))s while moving"
                + " — asking again (\(policy.restarts))", important: true)
            // The session is deliberately kept across the restart. Letting
            // it go and taking a new one leaves an instant holding none,
            // and that instant is exactly when the app is least safe: it
            // has just admitted it is getting nothing.
            manager.stopUpdatingLocation()
            beginUpdates(profile)
        case .stopContinuousUpdates:
            manager.stopUpdatingLocation()
            session?.invalidate()
            session = nil
            manager.showsBackgroundLocationIndicator = false
            stopTicking()
        case .setAccuracy(let accuracy):
            // No stopping and starting: the updates keep running, which is
            // the whole point of resting. Changing this property is what
            // the battery saving now costs.
            manager.desiredAccuracy = accuracy.coreLocationValue
            log("accuracy", "Now \(accuracy.describedBriefly)")
        case .confirmStillness:
            askWhetherItWasReallyStill()
        case let .setGeofence(center, radius):
            geofence.setAnchor(CLLocationCoordinate2D(center), radius: radius)
        case .clearGeofence:
            geofence.clearAnchor()
        case .breakTrace:
            // Nothing to join to. Going to sleep, starting a drive and
            // switching recording off all arrive here, and in none of them
            // does the other half of a walk follow — so whatever was held
            // during the rest is let go of unwritten.
            restingHeld.removeAll()
            tracer.breakTrace()
            thinner.reset()
        case .joinAcrossRest:
            // Somebody is walking again. A rest that is being bridged is
            // not a break: writing the sparse bridge keeps the fixes closer
            // together than the two minutes that splits a walk, so the two
            // halves stay one walk — and only because real recorded
            // positions join them, never because a connection was assumed.
            // With nothing good enough to bridge with, the break stands.
            let bridged = bridgeTheRest()
            if bridged == 0 {
                tracer.breakTrace()
            }
            thinner.reset()
        }
    }

    private func beginUpdates(_ profile: LocationProfile) {
        manager.activityType = profile == .vehicle ? .automotiveNavigation : .fitness
        manager.desiredAccuracy = policy.accuracy.coreLocationValue
        // Every fix the phone has, not every fifth metre. The thinning that
        // the distance filter used to do is in `FixThinner` now, after the
        // policy has seen the fix — because a filtered-out fix is still
        // proof that recording is alive, and that proof is what keeps the
        // app from being suspended.
        manager.distanceFilter = kCLDistanceFilterNone
        manager.showsBackgroundLocationIndicator = true
        beginSession()
        manager.startUpdatingLocation()
        startTicking()
    }

    /// Created whenever updates run, which includes the relaunch case: iOS
    /// wakes the app for a geofence or a significant change, the policy
    /// starts updates, and the session comes back with them.
    private func beginSession() {
        guard session == nil else { return }
        session = CLBackgroundActivitySession()
    }

    /// The policy wants to switch GPS off and is asking for evidence
    /// first. Core Motion's history is the only thing that can give it:
    /// live updates have been silent, which is exactly the ambiguity.
    private func askWhetherItWasReallyStill() {
        let window = policy.configuration.sleepDuration
        let since = Date(timeIntervalSinceNow: -window)
        motion.recentlyMoved(since: since) { [weak self] moved in
            guard let self else { return }
            log("stillness", moved ? "Core Motion remembers movement — staying awake"
                                   : "Core Motion saw nothing move — GPS off")
            handle(.stillnessChecked(moved: moved, at: Date().timeIntervalSince1970))
        }
    }

    /// How much of the walk the app was actually running for.
    ///
    /// The tick fires every 30 s while recording. If it is late, the app
    /// was not running in between — iOS had suspended it. Comparing the
    /// time the ticks account for with the time on the clock is the
    /// cheapest suspension detector there is, and it is the number that
    /// says whether any of this worked: a day showing 19 minutes of
    /// background for a 66 minute walk is the bug, stated in one figure.
    private func noteTick() {
        let now = Date()
        // Written down every tick, and said out loud every five minutes.
        // The mark is what lets the next launch say when the app was last
        // alive instead of shrugging; the heartbeat is what makes a silent
        // stop visible in the log as a hole of a known size.
        life.mark(mode: describeState())
        // The activity in progress is extended as it is watched, so a stop
        // mid-walk leaves behind a record of how much of it the app saw.
        history?.keepAlive()
        if now.timeIntervalSince(lastHeartbeat) >= Self.heartbeatInterval {
            lastHeartbeat = now
            log("alive", describeState(), important: true)
        }
        defer { trial.lastTick = now }
        guard let last = trial.lastTick else { return }
        let elapsed = now.timeIntervalSince(last)
        let awake = min(elapsed, Self.tickInterval * 1.5)
        trial.awake += awake
        trial.secondsAt[policy.accuracy.describedBriefly, default: 0] += awake
        if elapsed > Self.tickInterval * 1.5 {
            trial.asleep += elapsed - awake
        }
    }

    /// Says what iOS knows about how the app last ended, and nothing
    /// more. Called once, at startup.
    func askWhyItEndedLastTime() {
        guard exits == nil else { return }
        let listener = ExitReasons { [weak self] line in
            self?.log("ended", line, important: true)
        }
        exits = listener
        listener.startListening()
    }

    /// Everything a walk is worth measuring by, in one line.
    func reportTrial(_ why: String) {
        guard trial.lastTick != nil else { return }
        let battery = UIDevice.current.batteryLevel
        log("trial", trial.summary(why: why, batteryNow: battery < 0 ? nil : Double(battery)))
    }

    /// Debug only: compare Best, 10 m and 100 m on a real pavement.
    var walkingAccuracy: LocationAccuracy { policy.configuration.walkingAccuracy }

    /// Whether the chosen walking accuracy is too coarse for anything
    /// stored to mean much. At that point the trial can still answer the
    /// battery question, which is the one it was built for.
    var batteryTrialOnly: Bool {
        switch policy.configuration.walkingAccuracy {
        case .best: return false
        case .metres(let m): return m > filter.configuration.maxHorizontalAccuracy
        }
    }

    /// How long it rests before switching GPS off: thirty minutes, ninety
    /// or three hours. Ninety is the default; the other two are here to be
    /// compared on real walks, since the only honest way to choose is to
    /// walk with each of them.
    var restBeforeSleeping: Double { policy.configuration.sleepDuration }

    func useRestBeforeSleeping(_ seconds: Double) {
        policy.useRestBeforeSleeping(seconds)
        log("trial", String(format: "Resting %.0f min before GPS goes off", seconds / 60),
            important: true)
    }

    /// Permission for Motion & Fitness lives in Settings and people
    /// change it, sometimes mid-walk.
    func checkMotionAvailability() {
        let usable = MotionMonitor.isUsable
        guard usable != policy.configuration.motionAvailable else { return }
        policy.motionBecame(available: usable)
        store.log("motion", usable
                  ? "Core Motion is available again"
                  : "Core Motion cannot be asked — falling back to timeouts",
                  battery: nil)
    }

    func useWalkingAccuracy(_ accuracy: LocationAccuracy) {
        for action in policy.useWalkingAccuracy(accuracy) { perform(action) }
        if batteryTrialOnly {
            log("trial", "Walking accuracy \(accuracy.describedBriefly) is coarser than the "
                + "\(Int(filter.configuration.maxHorizontalAccuracy)) m filter — "
                + "measuring battery only, storing nothing")
        } else {
            log("trial", "Walking accuracy \(accuracy.describedBriefly)")
        }
        log("trial", "Walking accuracy set to \(accuracy.describedBriefly)")
        trial.restart(battery: UIDevice.current.batteryLevel)
    }

    private func startTicking() {
        guard tickTimer == nil else { return }
        tickTimer = Timer.scheduledTimer(withTimeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.noteTick()
                self?.handle(.tick(at: Date().timeIntervalSince1970))
            }
        }
    }

    private func stopTicking() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    // MARK: Fixes

    private func receive(_ locations: [CLLocation]) {
        noteArrival(count: locations.count)
        for location in locations {
            let sample = LocationSample(location)
            switch policy.mode {
            case .moving:
                // A coarse-accuracy trial measures battery, not route.
                // PointFilter throws away anything worse than fifty
                // metres, so asking iOS for hundred-metre fixes and then
                // storing the survivors would record almost nothing and
                // call it a comparison. The fixes still arrive and still
                // drive the policy; they are simply not painted on the
                // map, so the trial costs no data.
                if batteryTrialOnly {
                    lastSample = sample
                    tally.coarse += 1
                } else {
                    record(sample)
                }
                handle(.location(sample))
            case .resting:
                // A hundred-metre fix is worth having as proof the updates
                // are alive, and as the first sign of moving again. It is
                // not worth painting a street with, so it is not stored at
                // the time — but it is held, because a shop stop of three
                // or four minutes used to leave a hole longer than the
                // tracer's two-minute limit and split one walk into two
                // disconnected pieces on the map.
                lastSample = sample
                tally.resting += 1
                holdWhileResting(sample)
                handle(.location(sample))
            case .stationary:
                // Continuous updates are off, so this is a significant-change fix.
                handle(.significantChange(sample))
            case .off:
                break
            }
        }
        reportTallyIfDue()
    }

    /// A gap in the arrivals is the symptom this whole change is about, so
    /// it is noticed as it happens rather than worked out afterwards.
    private func noteArrival(count: Int) {
        let now = Date()
        // Only while moving, and only measured from the moment moving
        // began. An hour parked with GPS off is not a gap in a walk, and
        // logging it as one buried the real gaps in noise.
        if case .moving = policy.mode, let last = lastFixArrived {
            let gap = now.timeIntervalSince(last)
            if gap >= Self.gapWorthLogging {
                log("gap", String(format: "%.0f s with no fixes while moving", gap))
            }
        }
        lastFixArrived = now
        tally.received += count
    }

    private func record(_ sample: LocationSample) {
        lastSample = sample
        switch filter.judge(sample) {
        case .kept:
            break
        case .vague:
            tally.vague += 1
            return
        case .tooSoon:
            tally.tooSoon += 1
            return
        case .teleport:
            tally.teleport += 1
            return
        }
        // Every fix above reached TrackingPolicy; only the ones that add a
        // line to the map are written down.
        guard thinner.keep(sample, profile: policy.profile) else {
            tally.thinned += 1
            return
        }
        tally.saved += 1
        store.append(sample)

        // The fix is kept whatever it was. The hexagons are a different
        // question: they are the count of ground covered on foot, and
        // they are written here, live, rather than by the snapping — so
        // without this a bus ride adds hexagons and "new today" the
        // moment it happens, and nothing downstream can take them back.
        //
        // Judged on what Core Motion is saying now, which is the only
        // thing available at this point in a walk. The stored history
        // gets a second, better look at the same question when the map is
        // rebuilt, and may disagree; the fixes are all still here for it.
        guard !policy.activity.isRiding else {
            tally.riding += 1
            return
        }
        let touches = tracer.add(sample)
        guard !touches.isEmpty else { return }
        coverage.add(store.record(touches))
    }

    /// Fixes taken while resting, kept in memory in case walking resumes.
    ///
    /// Not stored when they arrive: most of them are a phone sitting on a
    /// table, and writing those down draws a scribble where somebody had
    /// a coffee. Kept, though, because if walking does resume they are the
    /// only evidence that the two halves are one walk.
    private func holdWhileResting(_ sample: LocationSample) {
        restingHeld.append(sample)
        let oldest = sample.timestamp - Self.holdRestingFor
        restingHeld.removeAll { $0.timestamp < oldest }
    }

    /// Writes a sparse bridge across a rest, when walking resumes.
    ///
    /// One fix every half minute at most, and only the accurate ones. That
    /// is enough to keep the fixes closer together than the two minutes
    /// that splits a walk, and far too sparse to draw indoor wander as a
    /// route. Every point written is a real recorded position; nothing
    /// here invents a connection, it only stops a real one being thrown
    /// away.
    @discardableResult
    private func bridgeTheRest() -> Int {
        defer { restingHeld.removeAll() }
        guard !restingHeld.isEmpty else { return 0 }
        // A rest happened in one place, so a held fix is only believable
        // if it agrees with where that place was. The middle value in each
        // direction says that, and a handful of wild indoor fixes cannot
        // drag it away. Anything further out than `bridgeSpread` is the
        // building's own wander, not a position, and drawing through it
        // would put the walk on whichever street the wander landed on.
        let latitudes = restingHeld.map(\.latitude).sorted()
        let longitudes = restingHeld.map(\.longitude).sorted()
        let anchor = GeoCoordinate(latitude: latitudes[latitudes.count / 2],
                                   longitude: longitudes[longitudes.count / 2])

        var written = 0
        var last: Double?
        for sample in restingHeld.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard sample.horizontalAccuracy > 0,
                  sample.horizontalAccuracy <= Self.bridgeAccuracy else { continue }
            guard Geo.distance(sample.coordinate, anchor) <= Self.bridgeSpread else { continue }
            if let last, sample.timestamp - last < Self.bridgeEvery { continue }
            last = sample.timestamp
            store.append(sample)
            written += 1
        }
        if written > 0 {
            tally.bridged += written
        }
        return written
    }

    private func reportTallyIfDue(force: Bool = false) {
        let now = Date()
        guard tally.received > 0 else { return }
        guard force || now.timeIntervalSince(lastTallyLog) >= Self.tallyInterval else { return }
        log("fixes", tally.summary(over: now.timeIntervalSince(lastTallyLog)))
        trial.received += tally.received
        trial.saved += tally.saved
        tally = FixTally()
        lastTallyLog = now
        reportTrial("so far")
    }
}

/// What the map says about recording. `recording` and `isRunning` are not
/// the same thing: recording can be switched on, authorised, and getting
/// nothing at all, which is the failure this is here to show.
enum RecordingHealth: Equatable, Sendable {
    /// Switched off, or not authorised.
    case off
    /// Moving, with fixes arriving.
    case recording
    /// Standing still. GPS is off on purpose, waiting to be woken.
    case waiting
    /// Moving, with nothing arriving. Something is wrong.
    case stalled
}

/// One walk's worth of measurement, for comparing accuracies on a real
/// pavement. Debug-shaped, but it costs nothing and it is the only way to
/// answer the battery question honestly.
private struct FieldTrial {
    var started = Date()
    var batteryAtStart: Double?
    var lastTick: Date?
    /// Seconds the ticks can account for, and seconds they cannot.
    var awake: TimeInterval = 0
    var asleep: TimeInterval = 0
    var secondsAt: [String: TimeInterval] = [:]
    var received = 0
    var saved = 0

    mutating func restart(battery: Float) {
        self = FieldTrial()
        batteryAtStart = battery < 0 ? nil : Double(battery)
    }

    func summary(why: String, batteryNow: Double?) -> String {
        let elapsed = Date().timeIntervalSince(started)
        var parts = [why, String(format: "%.0f min", elapsed / 60)]
        if elapsed > 0 {
            parts.append(String(format: "app awake %.0f%% of it", 100 * awake / elapsed))
        }
        let spread = secondsAt.sorted { $0.value > $1.value }
            .map { String(format: "%@ %.0fm", $0.key, $0.value / 60) }
        if !spread.isEmpty { parts.append(spread.joined(separator: " / ")) }
        parts.append("\(received) fixes, \(saved) saved")
        if let batteryAtStart, let batteryNow {
            let used = (batteryAtStart - batteryNow) * 100
            parts.append(String(format: "battery %.0f%%→%.0f%% (%.1f%% used", 
                                batteryAtStart * 100, batteryNow * 100, used)
                         + (elapsed > 300 ? String(format: ", %.1f%%/h)", used * 3600 / elapsed) : ")"))
        }
        return parts.joined(separator: ", ")
    }
}

/// Fixes received, and what became of them. Logged as one line every few
/// minutes rather than one line each, so the log stays readable.
private struct FixTally {
    var received = 0
    var saved = 0
    var vague = 0
    var tooSoon = 0
    var teleport = 0
    var thinned = 0
    var resting = 0
    /// Arrived during a coarse-accuracy battery trial, so deliberately
    /// not stored.
    var coarse = 0
    /// Stored, but not counted as ground covered, because it was a ride.
    var riding = 0
    /// Written at the end of a rest, to keep one walk in one piece.
    var bridged = 0

    func summary(over seconds: TimeInterval) -> String {
        var parts = ["\(received) in \(Int(seconds / 60))m", "\(saved) saved"]
        if thinned > 0 { parts.append("\(thinned) too close") }
        if resting > 0 { parts.append("\(resting) while resting") }
        if coarse > 0 { parts.append("\(coarse) in a battery trial, not stored") }
        if riding > 0 { parts.append("\(riding) while riding, kept but not counted") }
        if bridged > 0 { parts.append("\(bridged) bridging a rest") }
        if vague > 0 { parts.append("\(vague) vague") }
        if tooSoon > 0 { parts.append("\(tooSoon) too soon") }
        if teleport > 0 { parts.append("\(teleport) teleport") }
        return parts.joined(separator: ", ")
    }
}

extension LocationRecorder: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated { receive(locations) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        let departed = visit.departureDate != .distantFuture
        MainActor.assumeIsolated {
            guard departed else {
                log("visit", "Arrived somewhere")
                return
            }
            log("visit", "Left a visit")
            // Departures can be reported late, so act on them as of now.
            handle(.visitDeparture(at: Date().timeIntervalSince1970))
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        MainActor.assumeIsolated {
            log("permission", "Changed — \(describeState())", important: true)
            switch status {
            case .authorizedAlways, .authorizedWhenInUse:
                startIfAuthorized()
            case .denied, .restricted:
                stop()
            default:
                break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let code = (error as? CLError)?.code
        MainActor.assumeIsolated {
            // locationUnknown is transient (no fix yet); not worth logging.
            guard code != .locationUnknown else { return }
            log("error", error.localizedDescription, important: true)
        }
    }
}

extension LocationAccuracy {
    /// The only place ReachCore's accuracy meets CoreLocation's constants.
    var coreLocationValue: CLLocationAccuracy {
        switch self {
        case .best:
            return kCLLocationAccuracyBest
        case .metres(let metres):
            // The named constants are what the system is tuned around, so
            // use them where they fit rather than a bare number.
            switch metres {
            case ..<20: return kCLLocationAccuracyNearestTenMeters
            case ..<200: return kCLLocationAccuracyHundredMeters
            case ..<2000: return kCLLocationAccuracyKilometer
            default: return kCLLocationAccuracyThreeKilometers
            }
        }
    }

    var describedBriefly: String {
        switch self {
        case .best: return "best"
        case .metres(let metres): return "\(Int(metres)) m"
        }
    }
}

extension LocationSample {
    init(_ location: CLLocation) {
        self.init(timestamp: location.timestamp.timeIntervalSince1970,
                  latitude: location.coordinate.latitude,
                  longitude: location.coordinate.longitude,
                  horizontalAccuracy: location.horizontalAccuracy,
                  speed: location.speed,
                  course: location.course)
    }
}

extension CLLocationCoordinate2D {
    init(_ coordinate: GeoCoordinate) {
        self.init(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }
}

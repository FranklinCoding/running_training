// Test-data generation. Debug builds only: App Review guideline 2.3.1 forbids
// hidden features, so none of this may exist in a Release binary. `swift test`
// builds in debug, so the tests still see it.
#if DEBUG
import Foundation

/// One generated trip: where it went, when, and how fast.
public struct Outing: Sendable {
    public var start: Date
    public var mode: TravelMode
    public var path: [GeoCoordinate]
    /// Metres between generated fixes. Coarser than 1 Hz for long histories,
    /// so a year of data is tens of thousands of rows rather than millions.
    /// Must stay well inside `CoverageTracer`'s 500 m jump limit.
    public var samplingMetres: Double

    public init(start: Date, mode: TravelMode, path: [GeoCoordinate], samplingMetres: Double = 25) {
        self.start = start
        self.mode = mode
        self.path = path
        self.samplingMetres = samplingMetres
    }

    public var samples: [LocationSample] {
        SyntheticWalk.samples(along: path, mode: mode, startingAt: start,
                              configuration: .spaced(every: samplingMetres, mode: mode,
                                                     seed: UInt64(bitPattern: Int64(start.timeIntervalSince1970))))
    }
}

/// Ready-made histories to design and test against.
///
/// Every preset is deterministic: the same preset and reference date always
/// produce the same walks, so a screenshot can be reproduced.
public enum TestPreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case newUser
    case oneMonth
    case oneYear
    case boroughLoyalist
    case explorer
    case everyTitle
    case realStreets
    case realStreetsYear
    case scenarios

    public var id: String { rawValue }

    /// Fixed so presets regenerate identically. Spelled for the unlock code.
    public static let defaultSeed: UInt64 = 0xB0DE_6A00

    public var title: String {
        switch self {
        case .newUser: return "New user"
        case .oneMonth: return "One month"
        case .oneYear: return "One year"
        case .boroughLoyalist: return "One-borough loyalist"
        case .explorer: return "Off the beaten path"
        case .everyTitle: return "Unlock every title"
        case .realStreets: return "Real streets"
        case .realStreetsYear: return "Real streets, a year"
        case .scenarios: return "The hard cases"
        }
    }

    public var detail: String {
        switch self {
        case .newUser: return "Nothing recorded. For empty states."
        case .oneMonth: return "A month of commutes and errands around Brooklyn and Manhattan."
        case .oneYear: return "A year of the same, for scrolling and panning with a lot of data."
        case .boroughLoyalist: return "Almost everything in Brooklyn, barely anywhere else."
        case .explorer: return "Thin coverage spread over all five boroughs."
        case .everyTitle: return "Engineered to satisfy as many Street Names rules as the data layer can express yet."
        case .realStreets:
            return "A fortnight of walks that follow real Brooklyn streets, for judging how the map looks."
        case .realStreetsYear:
            return "A year of those same walks, for seeing whether well-walked streets stay readable or fill in."
        case .scenarios:
            return "One of each hard case, on real streets: round a block, a park path, across "
                + "a lawn, over a bridge, two parallel streets, Midtown drift and a subway gap."
        }
    }

    /// New York time. Presets place walks at particular hours, so they have to
    /// be built against the city's calendar rather than wherever the Mac is.
    public static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt
        return calendar
    }

    /// The walks this preset is made of, the most recent ending on `endingOn`.
    ///
    /// Generators lay walks out on a daily clock, so the most recent day
    /// produces evening walks that have not happened yet. Those are dropped
    /// here: test data that runs into the future would make "today" and
    /// "last walk" wrong on every screen built on top of it.
    /// The walks this preset is made of.
    ///
    /// Hand the real street network in and every route is laid on real
    /// streets and paths, with GPS error put back on top, which is what the
    /// app does. Leave it out and the old invented grid is used instead, so
    /// the unit tests that have no bundle to read still run.
    public func outings(endingOn end: Date, seed: UInt64 = TestPreset.defaultSeed,
                        network: StreetNetwork? = nil) -> [Outing] {
        generate(endingOn: end, seed: seed, network: network).filter { $0.start <= end }
    }

    private func generate(endingOn end: Date, seed: UInt64,
                          network: StreetNetwork?) -> [Outing] {
        switch self {
        case .newUser:
            return []
        case .oneMonth:
            return Self.history(days: 30, endingOn: end, seed: seed, network: network)
        case .oneYear:
            return Self.history(days: 365, endingOn: end, seed: seed &+ 1, network: network)
        case .boroughLoyalist:
            return Self.loyalist(endingOn: end, seed: seed &+ 2, network: network)
        case .explorer:
            return Self.explorer(endingOn: end, seed: seed &+ 3, network: network)
        case .everyTitle:
            return Self.everyTitle(endingOn: end, seed: seed &+ 4)
        case .realStreets:
            return Self.realStreets(endingOn: end, seed: seed &+ 5, network: network)
        case .realStreetsYear:
            return Self.realStreets(endingOn: end, seed: seed &+ 5, days: 365, network: network)
        case .scenarios:
            return Self.scenarios(endingOn: end, seed: seed &+ 6, network: network)
        }
    }
}

// MARK: - Generators

extension TestPreset {
    private static let home = TestCity.brooklyn
    private static let work = TestCity.manhattan

    /// How far the GPS wanders in each part of town.
    ///
    /// Midtown is the worst of it: glass and steel on both sides of a
    /// narrow street send the signal round twice before it arrives. Open
    /// Brooklyn is a quarter of that. These numbers are what the matcher
    /// has to cope with, so the test data has to have them.
    private static func drift(near place: GeoCoordinate) -> Double {
        let midtown = GeoCoordinate(latitude: 40.7549, longitude: -73.9840)
        let downtown = GeoCoordinate(latitude: 40.7074, longitude: -74.0113)
        let toMidtown = StreetNetwork.metres(place, midtown)
        let toDowntown = StreetNetwork.metres(place, downtown)
        if min(toMidtown, toDowntown) < 2_500 { return 20 }
        if min(toMidtown, toDowntown) < 5_000 { return 12 }
        return 7
    }

    /// One walk on the real network, with GPS error on it.
    ///
    /// Falls back to the invented grid when there is no network to read,
    /// which is how the unit tests run without the app's bundle.
    private static func walk(metres: Double, around area: TestCity.Area,
                             spread: Double = 0, network: StreetNetwork?,
                             rng: inout SplitMix64) -> [GeoCoordinate] {
        guard let network else {
            var router = GridRouter(area: area, seed: rng.next())
            return spread > 0
                ? router.route(metres: metres, spread: spread)
                : router.route(metres: metres)
        }
        // Somewhere in the neighbourhood, not always the same corner.
        let reach = max(spread, 700)
        let place = GeoCoordinate(
            latitude: area.centre.latitude
                + rng.nextDouble(in: -reach...reach) / StreetNetwork.metresPerDegree,
            longitude: area.centre.longitude
                + rng.nextDouble(in: -reach...reach)
                / (StreetNetwork.metresPerDegree * StreetNetwork.longitudeScale))
        var router = NetworkRouter(network: network, seed: rng.next())
        let clean = router.route(metres: metres, from: place)
        guard clean.count > 2 else {
            var fallback = GridRouter(area: area, seed: rng.next())
            return fallback.route(metres: metres)
        }
        let dense = Scenarios.densify(clean, everyMetres: 12)
        return NetworkRouter.drifted(dense, metres: drift(near: place), seed: rng.next())
    }

    /// The hard cases, one after another over a fortnight.
    private static func scenarios(endingOn end: Date, seed: UInt64,
                                  network: StreetNetwork?) -> [Outing] {
        guard let network else { return [] }
        let calendar = calendar
        var outings: [Outing] = []
        for (index, scenario) in Scenarios.all(network: network, seed: seed).enumerated() {
            guard let day = calendar.date(byAdding: .day, value: -(index * 2), to: end),
                  let start = at(hour: 9 + index, minute: 15, on: day, calendar: calendar)
            else { continue }
            outings.append(Outing(start: start, mode: .walk,
                                  path: scenario.recorded, samplingMetres: 10))
        }
        return outings.sorted { $0.start < $1.start }
    }

    /// A generator for one calendar day, so that day's walks are the same
    /// whenever the preset is built.
    ///
    /// One stream shared by every day looked fine until a preset was
    /// rebuilt a week later: the generators branch on whether a day is a
    /// weekend, so a different end date takes a different branch on day
    /// one, the stream diverges, and every route after it is re-rolled.
    /// A year's totals moved by a third between two builds of the same
    /// preset. Keyed by the date itself, a day is stable and only the ends
    /// of the window move.
    private static func generator(for day: Date, seed: UInt64, calendar: Calendar) -> SplitMix64 {
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        let key = UInt64((parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0))
        return SplitMix64(seed: seed &+ key &* 2_654_435_761)
    }


    /// Commute-and-errands daily rhythm, the shape most real histories take.
    private static func history(days: Int, endingOn end: Date, seed: UInt64,
                                network: StreetNetwork? = nil) -> [Outing] {
        let calendar = calendar
        var outings: [Outing] = []

        for dayOffset in stride(from: days - 1, through: 0, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -dayOffset, to: end) else { continue }
            var rng = generator(for: day, seed: seed, calendar: calendar)
            let weekday = calendar.component(.weekday, from: day)
            let isWeekend = weekday == 1 || weekday == 7

            if isWeekend {
                // One longer wander, late morning.
                let area = rng.nextInt(in: 0...1) == 0 ? home : work
                let wander = walk(metres: Double(rng.nextInt(in: 2500...4500)), around: area,
                                  network: network, rng: &rng)
                if let start = at(hour: 10, minute: rng.nextInt(in: 0...50), on: day, calendar: calendar) {
                    outings.append(Outing(start: start, mode: .walk, path: wander))
                }
            } else {
                // Out in the morning, back in the evening, along similar streets.
                let toStation = walk(metres: Double(rng.nextInt(in: 700...1100)), around: home,
                                     network: network, rng: &rng)
                if let start = at(hour: 8, minute: rng.nextInt(in: 0...45), on: day, calendar: calendar) {
                    outings.append(Outing(start: start, mode: .walk, path: toStation))
                }

                let aboutWork = walk(metres: Double(rng.nextInt(in: 500...900)), around: work,
                                     network: network, rng: &rng)
                if let start = at(hour: 9, minute: rng.nextInt(in: 0...30), on: day, calendar: calendar) {
                    outings.append(Outing(start: start, mode: .walk, path: aboutWork))
                }
                if let start = at(hour: 18, minute: rng.nextInt(in: 0...50), on: day, calendar: calendar) {
                    // Home the way they came, give or take.
                    outings.append(Outing(start: start, mode: .walk, path: toStation.reversed()))
                }
            }
        }
        return outings
    }


    /// A fortnight of walks along streets that exist, for judging how an
    /// explored layer reads. The generated grids are fine for volume but
    /// they cut across blocks, so a ribbon drawn on them can only ever look
    /// like a stain. These go where a person could walk.
    private static func realStreets(endingOn end: Date, seed: UInt64,
                                    days: Int = 14,
                                    network: StreetNetwork? = nil) -> [Outing] {
        let calendar = calendar
        var outings: [Outing] = []
        let walks = BrooklynStreets.all

        for dayOffset in stride(from: days - 1, through: 0, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -dayOffset, to: end) else { continue }
            var rng = generator(for: day, seed: seed, calendar: calendar)
            // One walk most days, two now and then, so some streets are
            // walked several times and others once: the repeats are what
            // make a layer look heavy or stay readable.
            let times = rng.nextInt(in: 0...4) == 0 ? 2 : 1
            for turn in 0..<times {
                let walk = walks[rng.nextInt(in: 0...(walks.count - 1))]
                guard let start = at(hour: turn == 0 ? rng.nextInt(in: 8...10) : rng.nextInt(in: 17...19),
                                     minute: rng.nextInt(in: 0...55), on: day, calendar: calendar)
                else { continue }
                // On the real network the hand-drawn line is only a hint:
                // it says roughly where, and the streets themselves say
                // exactly where.
                let path: [GeoCoordinate]
                if let network, let first = walk.path.first {
                    var router = NetworkRouter(network: network, seed: rng.next())
                    let clean = router.route(metres: BrooklynStreets.length(of: walk), from: first)
                    path = clean.count > 2
                        ? NetworkRouter.drifted(Scenarios.densify(clean, everyMetres: 12),
                                                metres: drift(near: first), seed: rng.next())
                        : walk.path
                } else {
                    path = walk.path
                }
                outings.append(Outing(start: start, mode: .walk, path: path,
                                      samplingMetres: 10))
            }
        }
        // The last outing is a single plain mile, so "one walk" always has
        // something ordinary to show.
        if let day = calendar.date(byAdding: .day, value: 0, to: end),
           let start = at(hour: 19, minute: 20, on: day, calendar: calendar), start <= end {
            outings.append(Outing(start: start, mode: .walk,
                                  path: BrooklynStreets.eveningMile.path, samplingMetres: 10))
        }
        return outings
    }

    /// Brooklyn almost exclusively: over 60% of everything, which is what the
    /// loyalty rules look for.
    private static func loyalist(endingOn end: Date, seed: UInt64,
                                 network: StreetNetwork? = nil) -> [Outing] {
        let calendar = calendar
        var outings: [Outing] = []

        for dayOffset in stride(from: 119, through: 0, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -dayOffset, to: end) else { continue }
            var rng = generator(for: day, seed: seed, calendar: calendar)
            let area = rng.nextInt(in: 0...9) == 0 ? TestCity.southBrooklyn : TestCity.brooklyn
            let route = walk(metres: Double(rng.nextInt(in: 1800...3600)), around: area,
                             spread: 1800, network: network, rng: &rng)
            if let start = at(hour: rng.nextInt(in: 8...19), minute: rng.nextInt(in: 0...59),
                              on: day, calendar: calendar) {
                outings.append(Outing(start: start, mode: .walk, path: route))
            }
            // Rare trips out of the borough, so it is loyalty and not isolation.
            if dayOffset % 23 == 0 {
                let away = walk(metres: 900, around: TestCity.manhattan,
                                network: network, rng: &rng)
                if let start = at(hour: 13, minute: 0, on: day, calendar: calendar) {
                    outings.append(Outing(start: start, mode: .walk, path: away))
                }
            }
        }
        return outings
    }

    /// Thin coverage everywhere rather than deep coverage anywhere.
    private static func explorer(endingOn end: Date, seed: UInt64,
                                 network: StreetNetwork? = nil) -> [Outing] {
        let calendar = calendar
        var outings: [Outing] = []

        for dayOffset in stride(from: 179, through: 0, by: -1) {
            guard dayOffset % 2 == 0,
                  let day = calendar.date(byAdding: .day, value: -dayOffset, to: end) else { continue }
            var rng = generator(for: day, seed: seed, calendar: calendar)
            let area = TestCity.all[rng.nextInt(in: 0...(TestCity.all.count - 1))]
            let mode: TravelMode = rng.nextInt(in: 0...4) == 0 ? .bike : .walk
            // Wide spread, so walks rarely overlap each other.
            let route = walk(metres: Double(rng.nextInt(in: 2000...5000)), around: area,
                             spread: 3500, network: network, rng: &rng)
            if let start = at(hour: rng.nextInt(in: 7...20), minute: rng.nextInt(in: 0...59),
                              on: day, calendar: calendar) {
                outings.append(Outing(start: start, mode: mode, path: route))
            }
        }
        return outings
    }

    /// Aimed at the Street Names rules.
    ///
    /// Only the rules the current data layer can express are covered: counts,
    /// hours of the day, days of the week, repeat passes, a gap and a return,
    /// and a presence in each borough. The rules that need real geography
    /// (neighborhoods, waterfront, parks, bridges, subway terminals, street
    /// busyness) arrive with the NYC Open Data work and are not generated here.
    private static func everyTitle(endingOn end: Date, seed: UInt64) -> [Outing] {
        let calendar = calendar
        var rng = SplitMix64(seed: seed)
        var outings: [Outing] = []

        // A broad base of coverage, for the city-rank thresholds.
        outings += history(days: 240, endingOn: end, seed: seed &+ 11)

        // At least 50 hexagons in every borough: "All Five".
        for area in TestCity.oneEach {
            var router = GridRouter(area: area, seed: rng.next())
            for week in 0..<4 {
                guard let day = calendar.date(byAdding: .day, value: -(week * 7 + 3), to: end),
                      let start = at(hour: 12, minute: rng.nextInt(in: 0...40), on: day, calendar: calendar)
                else { continue }
                outings.append(Outing(start: start, mode: .walk,
                                      path: router.route(metres: 1600, spread: 1200)))
            }
        }

        // One hexagon passed on 100 separate occasions, each over half an hour
        // apart so `CellVisitRule` counts them: "Creature of Habit".
        let corner = Geo.destination(from: home.centre, metres: 240, bearing: home.gridBearing)
        var habit = GridRouter(area: home, seed: rng.next())
        let stoop = habit.pass(through: corner)
        for occasion in 0..<100 {
            guard let day = calendar.date(byAdding: .day, value: -(occasion / 2 + 1), to: end),
                  let start = at(hour: occasion % 2 == 0 ? 7 : 19, minute: 15, on: day, calendar: calendar)
            else { continue }
            outings.append(Outing(start: start, mode: .walk, path: stoop, samplingMetres: 10))
        }

        // Time-of-day rules. Each needs 100-200 new hexagons inside its window,
        // so each gets its own patch of the city on its own day.
        let windows: [(hour: Int, metres: Double, area: TestCity.Area, dayOffset: Int)] = [
            (23, 9000, TestCity.lowerManhattan, 12),   // Night Shift (11pm-5am)
            (1, 9000, TestCity.queens, 19),            // Night Shift, after midnight
            (5, 9000, TestCity.southBrooklyn, 26),     // Beat the Bakery (5-7am)
            (11, 5000, TestCity.farQueens, 33),        // Long Lunch (weekday 11am-2pm)
        ]
        for window in windows {
            var router = GridRouter(area: window.area, seed: rng.next())
            guard var day = calendar.date(byAdding: .day, value: -window.dayOffset, to: end) else { continue }
            // Long Lunch must land on a weekday.
            if window.hour == 11 {
                while calendar.component(.weekday, from: day) == 1 || calendar.component(.weekday, from: day) == 7 {
                    guard let shifted = calendar.date(byAdding: .day, value: -1, to: day) else { break }
                    day = shifted
                }
            }
            if let start = at(hour: window.hour, minute: 10, on: day, calendar: calendar) {
                outings.append(Outing(start: start, mode: .bike,
                                      path: router.route(metres: window.metres, spread: 2500)))
            }
        }

        // 300+ new hexagons on Sundays: "Sunday Drifter".
        var sundayRouter = GridRouter(area: TestCity.bronx, seed: rng.next())
        var sundaysFound = 0
        var cursor = end
        while sundaysFound < 4 {
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
            guard calendar.component(.weekday, from: cursor) == 1 else { continue }
            sundaysFound += 1
            if let start = at(hour: 11, minute: 0, on: cursor, calendar: calendar) {
                outings.append(Outing(start: start, mode: .bike,
                                      path: sundayRouter.route(metres: 7000, spread: 3000)))
            }
        }

        // 150 new hexagons in one day: "Took the Long Way".
        var longDay = GridRouter(area: TestCity.statenIsland, seed: rng.next())
        if let day = calendar.date(byAdding: .day, value: -40, to: end) {
            for hour in [9, 13, 16] {
                if let start = at(hour: hour, minute: 0, on: day, calendar: calendar) {
                    outings.append(Outing(start: start, mode: .bike,
                                          path: longDay.route(metres: 5000, spread: 3000)))
                }
            }
        }

        // New hexagons after 30 clear days: "Back in Town". The base history
        // above stops 240 days back, so this pair sits beyond it.
        var returning = GridRouter(area: TestCity.manhattan, seed: rng.next())
        for (offset, metres) in [(300, 2500.0), (268, 2500.0)] {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: end),
                  let start = at(hour: 15, minute: 0, on: day, calendar: calendar) else { continue }
            outings.append(Outing(start: start, mode: .walk, path: returning.route(metres: metres, spread: 2000)))
        }

        // 29 February, if one has gone by recently enough to be plausible.
        if let leapDay = mostRecentLeapDay(before: end, calendar: calendar),
           let start = at(hour: 14, minute: 0, on: leapDay, calendar: calendar) {
            var router = GridRouter(area: TestCity.lowerManhattan, seed: rng.next())
            outings.append(Outing(start: start, mode: .walk, path: router.route(metres: 2000)))
        }

        return outings.sorted { $0.start < $1.start }
    }

    // MARK: Calendar helpers

    private static func at(hour: Int, minute: Int, on day: Date, calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
    }

    static func mostRecentLeapDay(before end: Date, calendar: Calendar) -> Date? {
        let year = calendar.component(.year, from: end)
        for candidate in stride(from: year, through: year - 8, by: -1) {
            var components = DateComponents()
            components.year = candidate
            components.month = 2
            components.day = 29
            components.hour = 12
            guard let date = calendar.date(from: components),
                  calendar.component(.month, from: date) == 2,
                  calendar.component(.day, from: date) == 29,
                  date < end else { continue }
            return date
        }
        return nil
    }
}
#endif

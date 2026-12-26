import XCTest
@testable import ReachCore

final class GeoPathTests: XCTestCase {
    func testBearingPointsTheRightWay() {
        XCTAssertEqual(Geo.bearing(from: barclays, to: offset(barclays, north: 100)), 0, accuracy: 0.5)
        XCTAssertEqual(Geo.bearing(from: barclays, to: offset(barclays, east: 100)), 90, accuracy: 0.5)
        XCTAssertEqual(Geo.bearing(from: barclays, to: offset(barclays, north: -100)), 180, accuracy: 0.5)
        XCTAssertEqual(Geo.bearing(from: barclays, to: offset(barclays, east: -100)), 270, accuracy: 0.5)
    }

    func testDestinationIsTheInverseOfDistanceAndBearing() {
        for bearing in stride(from: 0.0, to: 360.0, by: 37) {
            let moved = Geo.destination(from: barclays, metres: 250, bearing: bearing)
            XCTAssertEqual(Geo.distance(barclays, moved), 250, accuracy: 1)
            XCTAssertEqual(Geo.bearing(from: barclays, to: moved), bearing, accuracy: 1)
        }
    }

    func testPathLengthAddsUpSegments() {
        XCTAssertEqual(Geo.pathLength([]), 0)
        XCTAssertEqual(Geo.pathLength([barclays]), 0)
        let path = [barclays, offset(barclays, north: 100), offset(barclays, north: 100, east: 100)]
        XCTAssertEqual(Geo.pathLength(path), 200, accuracy: 1)
    }

    func testPointAlongPathWalksAndClampsAtTheEnd() {
        let path = [barclays, offset(barclays, north: 100), offset(barclays, north: 100, east: 100)]
        let quarter = try? XCTUnwrap(Geo.point(along: path, metres: 50))
        XCTAssertEqual(Geo.distance(quarter!.coordinate, barclays), 50, accuracy: 1)
        XCTAssertEqual(quarter!.bearing, 0, accuracy: 0.5)

        let corner = try? XCTUnwrap(Geo.point(along: path, metres: 150))
        XCTAssertEqual(Geo.distance(corner!.coordinate, offset(barclays, north: 100, east: 50)), 0, accuracy: 1)
        XCTAssertEqual(corner!.bearing, 90, accuracy: 0.5)

        // Past the end, it stops at the last point rather than running on.
        let beyond = try? XCTUnwrap(Geo.point(along: path, metres: 10_000))
        XCTAssertEqual(Geo.distance(beyond!.coordinate, path.last!), 0, accuracy: 0.1)
    }
}

#if DEBUG
final class SyntheticWalkTests: XCTestCase {
    private let noon = Date(timeIntervalSince1970: 1_790_859_600)

    private func straightKilometre() -> [GeoCoordinate] {
        [barclays, offset(barclays, north: 1000)]
    }

    func testEmptyAndSinglePointPaths() {
        XCTAssertTrue(SyntheticWalk.samples(along: [], mode: .walk, startingAt: noon).isEmpty)
        let tap = SyntheticWalk.samples(along: [barclays], mode: .walk, startingAt: noon)
        XCTAssertEqual(tap.count, 1)
        XCTAssertEqual(tap[0].speed, 0)
    }

    func testWalkCoversThePathAtTheRightSpeed() {
        let samples = SyntheticWalk.samples(along: straightKilometre(), mode: .walk, startingAt: noon,
                                            configuration: .init(jitter: 0))
        // 1000 m at 1.4 m/s, one fix a second.
        XCTAssertEqual(Double(samples.count), 1000 / 1.4, accuracy: 2)
        XCTAssertEqual(samples[0].timestamp, noon.timeIntervalSince1970)
        XCTAssertEqual(samples[1].timestamp - samples[0].timestamp, 1, accuracy: 1e-9)
        XCTAssertEqual(samples[0].speed, TravelMode.walk.metresPerSecond)
        XCTAssertEqual(samples[0].course, 0, accuracy: 0.5)
        // Starts where the path starts and ends where it ends.
        XCTAssertEqual(Geo.distance(samples.first!.coordinate, barclays), 0, accuracy: 1)
        XCTAssertEqual(Geo.distance(samples.last!.coordinate, straightKilometre().last!), 0, accuracy: 1)
    }

    func testFasterModesProduceFewerFixesForTheSamePath() {
        let walk = SyntheticWalk.samples(along: straightKilometre(), mode: .walk, startingAt: noon)
        let drive = SyntheticWalk.samples(along: straightKilometre(), mode: .drive, startingAt: noon)
        XCTAssertGreaterThan(walk.count, drive.count * 5)
        XCTAssertEqual(SyntheticWalk.duration(of: straightKilometre(), mode: .drive), 1000 / 11.0, accuracy: 1)
    }

    func testGeneratedFixesSurviveTheRealFilter() {
        for mode in TravelMode.allCases {
            let samples = SyntheticWalk.samples(along: straightKilometre(), mode: mode, startingAt: noon)
            var filter = PointFilter()
            let accepted = samples.filter { filter.accept($0) }
            XCTAssertEqual(accepted.count, samples.count, "\(mode) lost fixes to PointFilter")
        }
    }

    func testGeneratedFixesTraceAContinuousRunOfCells() {
        let samples = SyntheticWalk.samples(along: straightKilometre(), mode: .walk, startingAt: noon)
        var tracer = CoverageTracer()
        let cells = samples.flatMap { tracer.add($0) }.map(\.cell)
        XCTAssertGreaterThan(cells.count, 20, "a kilometre should cross more than 20 hexagons")
        // Every step lands in a neighbour of the one before: no holes, no jumps.
        for (a, b) in zip(cells, cells.dropFirst()) {
            XCTAssertTrue(H3.areNeighbors(a, b), "trace jumped between non-adjacent cells")
        }
    }

    func testACleanStraightLineNeverRevisitsACell() {
        // With jitter the path legitimately wobbles back over a boundary it
        // just crossed, so the no-revisit claim only holds for a clean line.
        let samples = SyntheticWalk.samples(along: straightKilometre(), mode: .walk, startingAt: noon,
                                            configuration: .init(jitter: 0))
        var tracer = CoverageTracer()
        let cells = samples.flatMap { tracer.add($0) }.map(\.cell)
        XCTAssertEqual(Set(cells).count, cells.count, "a straight line should not revisit a cell")
    }

    func testSameSeedGivesIdenticalWalks() {
        let a = SyntheticWalk.samples(along: straightKilometre(), mode: .walk, startingAt: noon,
                                      configuration: .init(seed: 99))
        let b = SyntheticWalk.samples(along: straightKilometre(), mode: .walk, startingAt: noon,
                                      configuration: .init(seed: 99))
        let c = SyntheticWalk.samples(along: straightKilometre(), mode: .walk, startingAt: noon,
                                      configuration: .init(seed: 100))
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
    }

    func testIntervalNeverFallsBelowTheFilterMinimum() {
        // A silly interval must not produce fixes the filter would drop.
        let samples = SyntheticWalk.samples(along: straightKilometre(), mode: .walk, startingAt: noon,
                                            configuration: .init(interval: 0.01))
        var filter = PointFilter()
        XCTAssertEqual(samples.filter { filter.accept($0) }.count, samples.count)
    }
}

final class TestPresetTests: XCTestCase {
    /// A Wednesday, so weekday/weekend branches are both reachable from here.
    private let reference = Date(timeIntervalSince1970: 1_790_859_600)

    private func cells(of outings: [Outing]) -> [CoverageTracer.Touch] {
        var tracer = CoverageTracer()
        var filter = PointFilter()
        var touches: [CoverageTracer.Touch] = []
        for outing in outings.sorted(by: { $0.start < $1.start }) {
            tracer.breakTrace()
            filter.reset()
            for sample in outing.samples where filter.accept(sample) {
                touches += tracer.add(sample)
            }
        }
        return touches
    }

    func testNewUserHasNothing() {
        XCTAssertTrue(TestPreset.newUser.outings(endingOn: reference).isEmpty)
    }

    func testEveryPresetIsDeterministic() {
        for preset in TestPreset.allCases {
            let a = preset.outings(endingOn: reference)
            let b = preset.outings(endingOn: reference)
            XCTAssertEqual(a.count, b.count, "\(preset) changed length between runs")
            for (x, y) in zip(a, b) {
                XCTAssertEqual(x.start, y.start, "\(preset) moved an outing")
                XCTAssertEqual(x.path.count, y.path.count, "\(preset) changed a path")
                XCTAssertEqual(x.path.first?.latitude, y.path.first?.latitude)
            }
        }
    }

    func testEveryPresetStaysInsideItsTimeWindowAndTheFilter() {
        for preset in TestPreset.allCases {
            let outings = preset.outings(endingOn: reference)
            for outing in outings {
                XCTAssertLessThanOrEqual(outing.start, reference, "\(preset) generated a walk in the future")
                XCTAssertGreaterThan(outing.path.count, 1, "\(preset) generated an empty path")

                var filter = PointFilter()
                let samples = outing.samples
                XCTAssertEqual(samples.filter { filter.accept($0) }.count, samples.count,
                               "\(preset) generated fixes the real filter rejects")
            }
        }
    }

    func testOneMonthLooksLikeAMonthOfWalking() {
        let outings = TestPreset.oneMonth.outings(endingOn: reference)
        let oldest = outings.map(\.start).min()!
        let days = reference.timeIntervalSince(oldest) / 86_400
        XCTAssertEqual(days, 29, accuracy: 2)

        let touches = cells(of: outings)
        let unique = Set(touches.map(\.cell))
        // A month of commuting covers a neighbourhood, not a borough.
        XCTAssertGreaterThan(unique.count, 400)
        XCTAssertLessThan(unique.count, 8000)
        for cell in unique {
            XCTAssertEqual(H3.resolution(of: cell), H3.coverageResolution)
        }
    }

    func testOneYearIsBiggerThanOneMonthButStaysManageable() {
        let month = TestPreset.oneMonth.outings(endingOn: reference)
        let year = TestPreset.oneYear.outings(endingOn: reference)
        XCTAssertGreaterThan(year.count, month.count * 8)
        let fixes = year.reduce(0) { $0 + $1.samples.count }
        XCTAssertLessThan(fixes, 400_000, "a year of test data should not be millions of rows")
    }

    func testLoyalistKeepsMostOfItsWalkingInOneBorough() {
        let outings = TestPreset.boroughLoyalist.outings(endingOn: reference)
        let touches = cells(of: outings)
        let unique = Array(Set(touches.map(\.cell)))
        XCTAssertGreaterThan(unique.count, 500, "loyalty rules need 500+ hexagons in the borough")

        // Within 8 km of the Brooklyn anchor stands in for "in Brooklyn" until
        // the real boundaries land in Stage 3.
        let home = TestCity.brooklyn.centre
        let nearHome = unique.filter {
            guard let centre = H3.center(of: $0) else { return false }
            return Geo.distance(centre, home) < 8000
        }
        XCTAssertGreaterThan(Double(nearHome.count) / Double(unique.count), 0.6)
    }

    func testExplorerSpreadsAcrossAllFiveBoroughs() {
        let outings = TestPreset.explorer.outings(endingOn: reference)
        let touches = cells(of: outings)
        let centres = Set(touches.map(\.cell)).compactMap { H3.center(of: $0) }

        for area in TestCity.oneEach {
            let near = centres.contains { Geo.distance($0, area.centre) < 6000 }
            XCTAssertTrue(near, "explorer never reached \(area.borough)")
        }
    }

    func testEveryTitleCoversTheRulesTheDataLayerCanExpress() {
        let outings = TestPreset.everyTitle.outings(endingOn: reference)
        let calendar = TestPreset.calendar

        // All five boroughs.
        let centres = Set(cells(of: outings).map(\.cell)).compactMap { H3.center(of: $0) }
        for area in TestCity.oneEach {
            XCTAssertTrue(centres.contains { Geo.distance($0, area.centre) < 6000 },
                          "no coverage in \(area.borough)")
        }

        // Each time-of-day window is used.
        let hours = outings.map { calendar.component(.hour, from: $0.start) }
        XCTAssertTrue(hours.contains { $0 >= 23 || $0 < 5 }, "nothing between 11pm and 5am")
        XCTAssertTrue(hours.contains { $0 >= 5 && $0 < 7 }, "nothing between 5 and 7am")
        XCTAssertTrue(hours.contains { $0 >= 11 && $0 < 14 }, "nothing at lunchtime")

        // Sundays, and a single heavy day.
        XCTAssertTrue(outings.contains { calendar.component(.weekday, from: $0.start) == 1 })
        let byDay = Dictionary(grouping: outings) { calendar.startOfDay(for: $0.start) }
        XCTAssertTrue(byDay.values.contains { $0.count >= 3 }, "no day with several long outings")

        // One hexagon passed on 100 separate occasions, half an hour apart.
        var passes: [H3Cell: Int] = [:]
        var lastSeen: [H3Cell: Double] = [:]
        for touch in cells(of: outings) {
            if CellVisitRule.countsAsNewPass(lastVisit: lastSeen[touch.cell], now: touch.timestamp) {
                passes[touch.cell, default: 0] += 1
            }
            lastSeen[touch.cell] = touch.timestamp
        }
        XCTAssertGreaterThanOrEqual(passes.values.max() ?? 0, 100, "no hexagon reached 100 passes")

        // A gap of over 30 days followed by new coverage.
        let starts = outings.map(\.start).sorted()
        let longestGap = zip(starts, starts.dropFirst()).map { $1.timeIntervalSince($0) }.max() ?? 0
        XCTAssertGreaterThan(longestGap, 30 * 86_400, "no 30-day gap to come back from")
    }

    func testLeapDayLookupFindsARealTwentyNinthOfFebruary() {
        let calendar = TestPreset.calendar
        let day = try? XCTUnwrap(TestPreset.mostRecentLeapDay(before: reference, calendar: calendar))
        XCTAssertEqual(calendar.component(.month, from: day!), 2)
        XCTAssertEqual(calendar.component(.day, from: day!), 29)
        XCTAssertLessThan(day!, reference)
    }
}
#endif

import XCTest
import ReachCore
@testable import Reach

/// The "Why?" screen's reading of a day.
///
/// The screen itself is a list; what has to be right is the reading
/// behind it — that every stretch comes back with the rule that decided
/// it, and that the numbers beside it are the numbers the rule read.
final class WhyTests: XCTestCase {
    /// A day with a walk, a ride and a walk in it reads back as three
    /// stretches, each one saying which rule decided it.
    func testADayReadsBackWithAReasonForEveryStretch() throws {
        let walk = fixes(from: 0, seconds: 300, metresPerSecond: 1.3, at: 40.68)
        let ride = fixes(from: 400, seconds: 200, metresPerSecond: 12, at: 40.69)
        let after = fixes(from: 700, seconds: 300, metresPerSecond: 1.3, at: 40.70)
        let samples = walk + ride + after
        let spells = [
            GapWitness.Spell(kind: .walking, start: 0, seconds: 300),
            GapWitness.Spell(kind: .automotive, start: 400, seconds: 200),
            GapWitness.Spell(kind: .walking, start: 700, seconds: 300),
        ]
        let reading = WhyScreen.judge(payloads: [], unsaved: samples, spells: spells,
                                      steps: [TravelJudge.Steps(start: 0, end: 300, steps: 540)],
                                      from: -10, to: 2_000)

        XCTAssertEqual(reading.fixes, samples.count)
        XCTAssertEqual(reading.spells, 3)
        XCTAssertEqual(reading.stepRecords, 1)
        XCTAssertFalse(reading.stretches.isEmpty)
        for line in reading.stretches {
            XCTAssertFalse(line.because.isEmpty, "every stretch has to say why")
            XCTAssertNotEqual(line.because, "no rule recorded a reason",
                              "\(line.travel) at \(Int(line.start)) came back unexplained")
            print(String(format: "WHY %@ %5.0f..%5.0f  %2d fixes  %.2f m/s  %3.0f m  %@",
                         "\(line.travel)", line.start, line.end, line.fixes,
                         line.pace, line.extent, line.because))
        }
        XCTAssertTrue(reading.stretches.contains { $0.travel == .onFoot },
                      "the walking has to be in there")
        XCTAssertTrue(reading.stretches.contains { $0.travel == .riding },
                      "and so does the ride")
    }

    /// The reason names the rule, not just the verdict: a walk Core Motion
    /// named and a walk it never saw are both walking, for different
    /// reasons, and telling them apart is the whole point of the screen.
    func testTheReasonDistinguishesTwoWaysOfBeingAWalk() throws {
        let samples = fixes(from: 0, seconds: 600, metresPerSecond: 1.3, at: 40.68)
        let told = WhyScreen.judge(
            payloads: [], unsaved: samples,
            spells: [GapWitness.Spell(kind: .walking, start: 0, seconds: 600)],
            steps: [], from: -10, to: 2_000)
        let silent = WhyScreen.judge(payloads: [], unsaved: samples, spells: [],
                                     steps: [], from: -10, to: 2_000)

        let toldWhy = try XCTUnwrap(told.stretches.first).because
        let silentWhy = try XCTUnwrap(silent.stretches.first).because
        print("WHY told: \(toldWhy)")
        print("WHY never asked: \(silentWhy)")
        XCTAssertTrue(toldWhy.contains("Core Motion said"))
        XCTAssertTrue(silentWhy.contains("never asked"))
        XCTAssertNotEqual(toldWhy, silentWhy)
    }

    /// Nothing recorded is said plainly rather than shown as an empty list.
    func testADayWithNothingOnItSaysSo() {
        let reading = WhyScreen.judge(payloads: [], unsaved: [], spells: [], steps: [],
                                      from: 0, to: 86_400)
        XCTAssertEqual(reading.fixes, 0)
        XCTAssertTrue(reading.stretches.isEmpty)
        XCTAssertNil(reading.firstFix)
    }

    /// Fixes along a straight line north, one every five seconds.
    private func fixes(from: Double, seconds: Double, metresPerSecond: Double,
                       at latitude: Double) -> [LocationSample] {
        var made: [LocationSample] = []
        var when = from
        while when <= from + seconds {
            let north = (when - from) * metresPerSecond / StreetNetwork.metresPerDegree
            made.append(LocationSample(timestamp: when, latitude: latitude + north,
                                       longitude: -73.97, horizontalAccuracy: 8,
                                       speed: metresPerSecond, course: 0))
            when += 5
        }
        return made
    }
}

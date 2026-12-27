import SwiftData
import XCTest
@testable import Reach

/// The battery log is how the recorder gets debugged, and the question it
/// has to answer is "what was the GPS doing all day". A log that stops
/// before the morning cannot answer it.
@MainActor
final class BatteryLogTests: XCTestCase {

    func testTheLogGoesBackFarEnoughToCoverADay() throws {
        XCTAssertGreaterThanOrEqual(EnamelSettingsHost.logLimit, 300,
                                    "the Recording tab showed 300; that is the floor")

        let schema = Schema([PointBatch.self, ExploredCell.self, RecorderLogEntry.self])
        let container = try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        let context = ModelContext(container)

        // A day of the GPS waking and sleeping: a few hundred lines.
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<900 {
            context.insert(RecorderLogEntry(date: start.addingTimeInterval(Double(index) * 90),
                                            kind: index.isMultiple(of: 2) ? "start" : "moving",
                                            message: "entry \(index)",
                                            battery: 0.5))
        }
        try context.save()

        var descriptor = FetchDescriptor<RecorderLogEntry>(
            sortBy: [SortDescriptor(\.date, order: .reverse)])
        descriptor.fetchLimit = EnamelSettingsHost.logLimit
        let shown = try context.fetch(descriptor)

        XCTAssertEqual(shown.count, EnamelSettingsHost.logLimit)
        XCTAssertEqual(shown.first?.message, "entry 899", "newest first")

        // Far enough back to still be in the same day's recording.
        let oldest = try XCTUnwrap(shown.last?.date)
        let span = try XCTUnwrap(shown.first?.date).timeIntervalSince(oldest)
        XCTAssertGreaterThan(span, 12 * 3_600,
                             "the log reaches back only \(span / 3_600) hours")
    }
}

#if DEBUG
import ReachCore
import SwiftUI

/// Why a day came out the way it did.
///
/// Fourteen rules run over a day's fixes in a fixed order, each able to
/// overturn the one before. When the map is wrong the useful question is
/// never what was decided but which rule decided it, and until now the
/// only way to find out was to add a print statement and build again.
///
/// Debug builds only, and it reads the real database without writing a
/// byte to it. There is no export and no share sheet: the whole point of
/// this app is that the history stays on the phone, and a screen that
/// puts a day of it on a pasteboard would be the one place it leaks.
///
/// It shows times, counts, speeds and accuracies, and no coordinates and
/// no street names — it is meant to be photographed and sent to somebody,
/// so nothing on it may say where anybody was.
struct WhyScreen: View {
    @Environment(TestModeController.self) private var testMode
    @State private var day = Calendar.current.startOfDay(for: Date())
    @State private var reading: Reading?
    @State private var working = false

    /// One day, judged.
    struct Reading {
        var stretches: [Line] = []
        var fixes = 0
        var spells = 0
        var stepRecords = 0
        var firstFix: Date?
        var lastFix: Date?
    }

    /// One stretch, with everything measurable about it.
    struct Line: Identifiable {
        var id: Double { start }
        var travel: TravelJudge.Travel
        var because: String
        var start: Double
        var end: Double
        var fixes: Int
        /// Metres covered per second, measured over windows rather than
        /// fix to fix, the same way the judge measures it.
        var pace: Double
        /// Straight-line metres from the first fix of the stretch to the
        /// furthest one, which is what the rules read as "went somewhere".
        var extent: Double
        var steps: Int?
        var accuracy: Double?
        var worstAccuracy: Double?
        /// The longest the fixes stopped arriving for, inside the stretch.
        var quietest: Double
    }

    var body: some View {
        content
            .task {
                // Opens on the last day there is anything to read, rather
                // than on a blank today: the question is almost always
                // about the walk somebody just took.
                guard reading == nil, !started else { return }
                started = true
                let store = testMode.isOn ? testMode.store : AppServices.shared.store
                if let last = store.lastRecordedDay() { day = last }
                await read()
            }
    }

    @State private var started = false

    private var content: some View {
        Form {
            Section {
                DatePicker("Day", selection: $day, displayedComponents: .date)
                    .onChange(of: day) { _, _ in reading = nil }
                Button(working ? "Reading…" : "Read this day") {
                    Task { await read() }
                }
                .disabled(working)
            } footer: {
                Text(testMode.isOn
                     ? "Test mode is on, so this reads the test database. "
                        + "Core Motion and the pedometer have nothing to say "
                        + "about generated walks, so every stretch here is "
                        + "decided by the fixes alone."
                     : "Reads the real recording, and changes nothing. "
                        + "Times, counts and speeds only: no places.")
            }

            if let reading {
                Section {
                    row("Fixes recorded", "\(reading.fixes)")
                    row("Core Motion spells", "\(reading.spells)")
                    row("Pedometer records", "\(reading.stepRecords)")
                    if let first = reading.firstFix, let last = reading.lastFix {
                        row("First fix", time(first.timeIntervalSince1970))
                        row("Last fix", time(last.timeIntervalSince1970))
                    }
                } header: {
                    Text("What was recorded")
                }

                if reading.stretches.isEmpty {
                    Section {
                        Text("Nothing was recorded on this day.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(reading.stretches) { line in
                        Section {
                            Text(line.because)
                                .font(.callout)
                            row("Fixes", "\(line.fixes)")
                            row("Pace", String(format: "%.2f m/s", line.pace))
                            row("Went", "\(Int(line.extent.rounded())) m from where it began")
                            if let steps = line.steps {
                                row("Steps", "\(steps)")
                            } else {
                                row("Steps", "no record")
                            }
                            if let accuracy = line.accuracy, let worst = line.worstAccuracy {
                                row("Accuracy", String(format: "%.0f m typical, %.0f m worst",
                                                       accuracy, worst))
                            }
                            if line.quietest > 0 {
                                row("Longest silence", "\(Int(line.quietest.rounded())) s")
                            }
                        } header: {
                            HStack {
                                Text(name(line.travel))
                                Spacer()
                                Text(time(line.start) + "–" + time(line.end)
                                     + "  ·  " + length(line.end - line.start))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Why?")
        .navigationBarTitleDisplayMode(.inline)
    }


    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .font(.footnote)
    }

    private func name(_ travel: TravelJudge.Travel) -> String {
        switch travel {
        case .onFoot: return "WALKING"
        case .riding: return "RIDE"
        case .unclear: return "UNCLEAR"
        }
    }

    private func time(_ at: Double) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSince1970: at))
    }

    private func length(_ seconds: Double) -> String {
        seconds < 90 ? "\(Int(seconds.rounded())) s"
                     : "\(Int((seconds / 60).rounded())) min"
    }

    // MARK: Reading the day

    @MainActor
    private func read() async {
        working = true
        defer { working = false }
        let services = AppServices.shared
        let from = Calendar.current.startOfDay(for: day)
        let to = from.addingTimeInterval(24 * 3600)
        // Whichever database the map is showing. Reading the real one
        // while the map shows test data would answer a question about a
        // day nobody is looking at.
        let store = testMode.isOn ? testMode.store : services.store
        // Read-only, and out of the same window the rest of the app uses.
        let (payloads, unsaved) = store.payloads(from: from, to: to)
        let spells = testMode.isOn ? [] : services.activity.spells(from: from, to: to)
        let steps = testMode.isOn ? [] : services.activity.steps(from: from, to: to)
        reading = await Task.detached {
            Self.judge(payloads: payloads, unsaved: unsaved, spells: spells, steps: steps,
                       from: from.timeIntervalSince1970, to: to.timeIntervalSince1970)
        }.value
    }

    /// The judging itself, off the main thread and away from SwiftData.
    nonisolated static func judge(payloads: [Data], unsaved: [LocationSample],
                                  spells: [GapWitness.Spell], steps: [TravelJudge.Steps],
                                  from: Double, to: Double) -> Reading {
        var samples: [LocationSample] = []
        for payload in payloads {
            samples.append(contentsOf: (try? PointCodec.decode(payload)) ?? [])
        }
        samples.append(contentsOf: unsaved)
        samples = samples
            .filter { $0.timestamp >= from && $0.timestamp < to }
            .sorted { $0.timestamp < $1.timestamp }

        var reading = Reading(fixes: samples.count, spells: spells.count,
                              stepRecords: steps.count)
        reading.firstFix = samples.first.map { Date(timeIntervalSince1970: $0.timestamp) }
        reading.lastFix = samples.last.map { Date(timeIntervalSince1970: $0.timestamp) }
        guard !samples.isEmpty else { return reading }

        for stretch in TravelJudge().judge(samples, spells: spells, steps: steps) {
            let inside = samples.filter {
                $0.timestamp >= stretch.start && $0.timestamp <= stretch.end
            }
            let usable = inside.filter { $0.horizontalAccuracy >= 0 }
            let counted = steps.filter { $0.start < stretch.end && $0.end > stretch.start }
            var quietest = 0.0
            for (a, b) in zip(inside, inside.dropFirst()) {
                quietest = max(quietest, b.timestamp - a.timestamp)
            }
            let accuracies = usable.map(\.horizontalAccuracy).sorted()
            reading.stretches.append(Line(
                travel: stretch.travel,
                because: stretch.because.isEmpty ? "no rule recorded a reason"
                                                 : stretch.because,
                start: stretch.start, end: stretch.end,
                fixes: inside.count,
                pace: pace(of: usable),
                extent: extent(of: usable),
                steps: counted.isEmpty ? nil : counted.reduce(0) { $0 + $1.steps },
                accuracy: accuracies.isEmpty ? nil : accuracies[accuracies.count / 2],
                worstAccuracy: accuracies.last,
                quietest: quietest))
        }
        return reading
    }

    /// Ground covered per second over thirty-second windows — the same
    /// measure the judge uses, so the number here is the number it read.
    private nonisolated static func pace(of inside: [LocationSample]) -> Double {
        guard let first = inside.first, let last = inside.last else { return 0 }
        let seconds = max(1, last.timestamp - first.timestamp)
        let window = max(1, min(30, seconds / 3))
        var covered = 0.0
        var anchor = first
        for sample in inside.dropFirst() where sample.timestamp - anchor.timestamp >= window {
            covered += Geo.distance(anchor.coordinate, sample.coordinate)
            anchor = sample
        }
        covered += Geo.distance(anchor.coordinate, last.coordinate)
        return covered / seconds
    }

    private nonisolated static func extent(of inside: [LocationSample]) -> Double {
        guard let first = inside.first else { return 0 }
        return inside.map { Geo.distance(first.coordinate, $0.coordinate) }.max() ?? 0
    }
}
#endif

#if DEBUG
import ReachCore
import SwiftUI

/// The test mode panel. Reachable only once unlocked, and only in debug builds.
struct TestModeScreen: View {
    @Environment(TestModeController.self) private var testMode
    @State private var confirmingPreset: TestPreset?

    var body: some View {
        Form {
            Section {
                Toggle("Show test data", isOn: Binding(get: { testMode.isOn },
                                                       set: { testMode.setOn($0) }))
                if testMode.isOn {
                    Label("The map is showing the test database. Real recording is still running into the real one.",
                          systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Test mode")
            } footer: {
                Text("\(testMode.cellCount.formatted()) hexagons in the test database.")
            }

            if let activity = testMode.activity {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(activity.label)
                        ProgressView(value: activity.fraction ?? 0)
                        Button("Stop", role: .destructive) { testMode.cancel() }
                    }
                }
            }

            Section {
                NavigationLink {
                    PathDrawingScreen()
                } label: {
                    Label("Draw a path", systemImage: "scribble.variable")
                }
                .disabled(testMode.isBusy)
            } footer: {
                Text("Draw a route, pick a pace and a date, and play it back through the real filter and tracer.")
            }

            Section {
                NavigationLink {
                    WhyScreen()
                } label: {
                    Label("Why?", systemImage: "questionmark.circle")
                }
            } footer: {
                Text("Pick a day of the real recording and see each stretch as "
                     + "walking, a ride or unclear, with the rule that decided it. "
                     + "Reads only; nothing leaves the phone.")
            }

            Section {
                NavigationLink {
                    DesignPreviewScreen()
                } label: {
                    Label("Design directions", systemImage: "paintpalette")
                }
                .disabled(testMode.isBusy)
            } footer: {
                Text("Stage 2: the Map and a borough page in each of the three directions, drawn from the test database.")
            }

            Section {
                ForEach(TestPreset.allCases) { preset in
                    Button {
                        confirmingPreset = preset
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(preset.title).foregroundStyle(.primary)
                            Text(preset.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(testMode.isBusy)
                }
            } header: {
                Text("Presets")
            } footer: {
                Text("Each preset replaces whatever is in the test database. Your real history is never touched.")
            }

            Section {
                // One tap, no confirmation: this only ever destroys generated
                // data, and any preset rebuilds in seconds.
                Button("Clear test data", role: .destructive) { testMode.clearTestData() }
                    .disabled(testMode.isBusy)
                Button("Lock test mode") { testMode.lock() }
            } footer: {
                Text("Clears the test database straight away. Your real recorded history is a separate file and is never touched.")
            }
        }
        .navigationTitle("Test mode")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Replace the test database?",
                            isPresented: Binding(get: { confirmingPreset != nil },
                                                 set: { if !$0 { confirmingPreset = nil } }),
                            titleVisibility: .visible) {
            if let preset = confirmingPreset {
                Button("Build \(preset.title.lowercased())") {
                    testMode.apply(preset)
                    confirmingPreset = nil
                }
                Button("Build it with gaps") {
                    testMode.applyWithGaps(preset)
                    confirmingPreset = nil
                }
            }
            Button("Cancel", role: .cancel) { confirmingPreset = nil }
        } message: {
            Text("This clears the test database first. Your real recorded history is in a separate file and is not affected.")
        }
    }
}

/// Persistent marker shown while test mode is on, so no screenshot of
/// generated data can be mistaken for a real map.
///
/// It sits in the bottom-leading corner, clear of navigation titles and of
/// the map's own controls, with a hairline border round the whole screen so
/// it still reads at a glance on a screen full of map.
struct TestModeMarker: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 0)
            .strokeBorder(Color.red.opacity(0.85), lineWidth: 2)
            .overlay(alignment: .bottomLeading) {
                Text("TEST")
                    .font(.caption2.weight(.heavy))
                    .kerning(0.8)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.red, in: UnevenRoundedRectangle(topLeadingRadius: 0,
                                                                      bottomLeadingRadius: 0,
                                                                      bottomTrailingRadius: 0,
                                                                      topTrailingRadius: 5))
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel("Test mode is on. The map is showing generated data, not your real history.")
    }
}
#endif

import ReachCore
import SwiftUI

private let palette = Palette.enamel
private let direction = DesignDirection.enamel

// MARK: Settings

/// Settings, with the Recording tab folded into it.
///
/// This is the one screen the brief lets be a list, because a list is what
/// settings are. What is painted is the frame around it: a sign at the top,
/// the direction's type, the direction's green on the switch. The
/// diagnostics stay exactly as they were, battery log and all, because
/// they are what the recorder gets debugged with.
struct EnamelSettingsScreen: View {
    @Binding var isRecording: Bool
    var locationState: String
    var motionState: String
    var needsPermission: Bool
    /// The live state of the recorder, the rows the Recording tab used to
    /// carry. Nil leaves a row out rather than inventing a value for it.
    var now: Now?
    var fixesToday: Int
    var metresToday: Double
    var hexagons: Int
    var log: [EnamelSettingsScreen.Entry]
    var version: String
    var openPermissions: (() -> Void)?
    var requestLocation: (() -> Void)?
    var close: (() -> Void)?
    /// What the Version row is for, besides saying the version. Debug only.
    var tapVersion: (() -> Void)?
    /// The way into test mode, once it is unlocked. Debug only.
    /// What part of the map is a guess rather than a recording.
    var guessedGround: AnyView?
    var testMode: AnyView?
    /// Today's raw track, as the Recording tab showed it.
    var todaysTrack: AnyView?

    struct Now {
        var state: String
        var profile: String
        var motion: String
        var lastFix: String
    }

    struct Entry: Identifiable {
        let id: Int
        let kind: String
        let message: String
        let date: Date
        let battery: Double?
    }

    var body: some View {
        ScrollViewReader { scroller in
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .id("top")
                recordingPlate
                group("PERMISSIONS") {
                    line("Location", locationState)
                    line("Motion & Fitness", motionState)
                }
                if needsPermission { permissionButtons }
                if let now {
                    group("NOW") {
                        line("State", now.state)
                        line("GPS profile", now.profile)
                        line("Motion", now.motion)
                        line("Last fix", now.lastFix)
                    }
                }
                group("PRIVACY") {
                    Text("Everything stays on this iPhone. No account, no servers, no analytics, and the app makes no network calls of its own.")
                        .font(ReachFont.body(15))
                        .foregroundStyle(palette.inkDim)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 10)
                }
                group("TODAY") {
                    line("Fixes recorded", Figures.count(fixesToday))
                    line("Distance", Figures.distance(metres: metresToday))
                    line("Hexagons, all time", Figures.count(hexagons))
                    if let todaysTrack { todaysTrack }
                }
                if let guessedGround {
                    group("FILLED-IN GAPS") { guessedGround }
                }
                group("DIAGNOSTICS") {
                    if log.isEmpty {
                        Text("Nothing logged yet.")
                            .font(ReachFont.body(15))
                            .foregroundStyle(palette.inkDim)
                            .padding(.vertical, 10)
                    }
                    ForEach(log) { entry in
                        logRow(entry)
                    }
                }
                if let testMode {
                    group("TEST MODE") { testMode }
                }
                group("MAP DATA") { credits }
                Text("Reach \(version)")
                    .font(ReachFont.label(direction, size: 10))
                    .tracking(1.2)
                    .foregroundStyle(palette.inkDim)
                    .padding(.horizontal, 20)
                    .padding(.top, 26)
                    // Seven taps on the version, then the code. The only
                    // way in, and it does nothing in a Release build
                    // because nothing is there to open.
                    .contentShape(Rectangle())
                    .onTapGesture { tapVersion?() }
                Color.clear.frame(height: 1).id("bottom")
            }
            .padding(.bottom, 30)
        }
        .background(palette.canvas)
        #if DEBUG
        // Lets a screenshot taken without a Simulator to swipe in reach
        // the battery log, which is right at the bottom of the page.
        .task {
            guard UserDefaults.standard.bool(forKey: "settingsAtBottom") else { return }
            try? await Task.sleep(for: .seconds(1))
            scroller.scrollTo("bottom", anchor: .bottom)
        }
        #endif
        }
    }

    /// The credit OpenStreetMap is owed, and that its licence requires.
    ///
    /// The streets, sidewalks, park paths, stairs and bridges Reach draws on
    /// and counts with are OpenStreetMap's, bundled with the app and never
    /// fetched — the phone asks nobody anything. The licence is ODbL 1.0,
    /// which wants attribution where a person can read it. This is that
    /// place, and `docs/licenses/OpenStreetMap-ODbL.txt` is the rest of it.
    private var credits: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Street map © OpenStreetMap contributors")
                .font(ReachFont.body(15))
                .foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("Open Database License (ODbL) 1.0")
                .font(ReachFont.body(13))
                .foregroundStyle(palette.inkDim)
            Link("openstreetmap.org/copyright",
                 destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                .font(ReachFont.body(13))
                .foregroundStyle(palette.signature)
            Text("Neighborhood boundaries from NYC Open Data. Both are bundled with the app — Reach never downloads a map or asks anyone where you are.")
                .font(ReachFont.body(13))
                .foregroundStyle(palette.inkDim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack {
            EnamelPlate {
                Text("SETTINGS")
                    .font(ReachFont.display(direction, size: 24, relativeTo: .title2))
                    .tracking(1.5)
                    .foregroundStyle(palette.inkOnSurface)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
            }
            Spacer(minLength: 0)
            if let close {
                Button(action: close) {
                    Text("DONE")
                        .font(ReachFont.label(direction, size: 12))
                        .tracking(1.6)
                        .foregroundStyle(palette.ink)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                }
                .accessibilityLabel("Close settings")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    /// The one control that matters, given its own sign.
    private var recordingPlate: some View {
        EnamelPlate {
            Toggle(isOn: $isRecording) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("RECORD WHERE I GO")
                        .font(ReachFont.label(direction, size: 12))
                        .tracking(1.5)
                        .foregroundStyle(palette.inkOnSurface)
                    Text(isRecording
                         ? "Running in the background. GPS goes off when you stand still."
                         : "Nothing is being recorded. Your map is kept.")
                        .font(ReachFont.body(13))
                        .foregroundStyle(palette.inkOnSurfaceDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(palette.live)
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
    }

    private var permissionButtons: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let requestLocation {
                plateButton("ALLOW LOCATION ALL THE TIME", action: requestLocation)
            }
            plateButton("OPEN IOS SETTINGS") { openPermissions?() }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    private func plateButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            EnamelPlate(fill: palette.support, keyline: palette.surface.opacity(0.85), corner: 6) {
                Text(title)
                    .font(ReachFont.label(direction, size: 12))
                    .tracking(1.6)
                    .foregroundStyle(Color(hex: 0x14201C))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
            }
            .modifier(SinkOnPress())
        }
        .buttonStyle(SignPress())
    }

    @ViewBuilder
    private func group<Content: View>(_ title: String,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .font(ReachFont.label(direction, size: 10))
                    .tracking(1.4)
                    .foregroundStyle(palette.inkDim)
                Spacer()
            }
            .padding(.bottom, 7)
            Rectangle().fill(palette.ink.opacity(0.75)).frame(height: 1.5)
            content()
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
    }

    private func line(_ name: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(name)
                    .font(ReachFont.body(16))
                    .foregroundStyle(palette.ink)
                Spacer(minLength: 8)
                Text(value)
                    .font(ReachFont.display(direction, size: 16, relativeTo: .body))
                    .foregroundStyle(palette.ink)
                    .monospacedDigit()
            }
            .padding(.vertical, 11)
            Rectangle().fill(palette.hairline).frame(height: 0.5)
        }
        .accessibilityElement(children: .combine)
    }

    private func logRow(_ entry: Entry) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.kind.uppercased())
                    .font(ReachFont.label(direction, size: 10))
                    .tracking(1.2)
                    .foregroundStyle(palette.ink)
                    .frame(width: 92, alignment: .leading)
                Text(entry.message)
                    .font(ReachFont.body(14))
                    .foregroundStyle(palette.inkDim)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(entry.date.formatted(.dateTime.hour().minute()))
                        .font(ReachFont.label(direction, size: 10))
                        .foregroundStyle(palette.inkDim)
                        .monospacedDigit()
                    if let battery = entry.battery {
                        Text("\(Int((battery * 100).rounded()))%")
                            .font(ReachFont.label(direction, size: 10))
                            .foregroundStyle(palette.inkDim)
                            .monospacedDigit()
                    }
                }
            }
            .padding(.vertical, 9)
            Rectangle().fill(palette.hairline).frame(height: 0.5)
        }
        .accessibilityElement(children: .combine)
    }
}

import SwiftUI

struct RootView: View {
    @AppStorage("onboardingComplete") private var onboardingComplete = false
    @Environment(LocationRecorder.self) private var recorder
    #if DEBUG
    @Environment(TestModeController.self) private var testMode
    #endif

    var body: some View {
        TabView {
            ExploredMapScreen()
                .tabItem { Label("Map", systemImage: "hexagon") }
            RecordingScreen()
                .tabItem { Label("Recording", systemImage: "waveform.path.ecg") }
            SettingsScreen()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        #if DEBUG
        // Stays put over every tab while test mode is on, so no screenshot of
        // generated data can be mistaken for a real map.
        .overlay {
            if testMode.isOn {
                TestModeMarker()
            }
        }
        #endif
        .fullScreenCover(isPresented: Binding(get: { !onboardingComplete }, set: { _ in })) {
            OnboardingView {
                onboardingComplete = true
                recorder.startIfAuthorized()
            }
        }
    }
}

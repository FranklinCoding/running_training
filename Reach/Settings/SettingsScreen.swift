import SwiftUI

/// Settings. Stage 2 restyles this and folds the Recording tab in; for now it
/// carries the recording switch, the permission state, and the way into test
/// mode.
struct SettingsScreen: View {
    @Environment(LocationRecorder.self) private var recorder
    @Environment(Permissions.self) private var permissions

    #if DEBUG
    @Environment(TestModeController.self) private var testMode
    @State private var versionTaps = 0
    @State private var askingForCode = false
    @State private var code = ""
    @State private var codeWasWrong = false
    #endif

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Record where I go", isOn: Binding(get: { recorder.isEnabled },
                                                              set: { recorder.setEnabled($0) }))
                } footer: {
                    Text(recorder.isEnabled
                         ? "Reach records in the background and turns GPS off when you stand still."
                         : "Nothing is being recorded. Your existing map is kept.")
                }

                Section("Permissions") {
                    LabeledContent("Location", value: permissions.locationDescription)
                    LabeledContent("Motion & Fitness", value: permissions.motionDescription)
                    if !permissions.hasAlways || !permissions.isMotionDecided {
                        Button("Open Settings") { permissions.openSettings() }
                    }
                }

                Section("Privacy") {
                    Text("Your location history is stored on this iPhone only. Reach has no account, no servers and no analytics, and makes no network calls of its own.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                #if DEBUG
                if testMode.isUnlocked {
                    Section {
                        NavigationLink {
                            TestModeScreen()
                        } label: {
                            LabeledContent {
                                Text(testMode.isOn ? "On" : "Off")
                            } label: {
                                Label("Test mode", systemImage: "testtube.2")
                            }
                        }
                    }
                }
                #endif

                Section {
                    LabeledContent("Version", value: version)
                        .contentShape(Rectangle())
                        #if DEBUG
                        .onTapGesture { registerVersionTap() }
                        #endif
                }
            }
            .navigationTitle("Settings")
            #if DEBUG
            .alert("Code", isPresented: $askingForCode) {
                TextField("Code", text: $code)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                Button("Unlock") {
                    codeWasWrong = !testMode.unlock(withCode: code)
                    code = ""
                }
                Button("Cancel", role: .cancel) { code = "" }
            } message: {
                Text(codeWasWrong ? "That isn't it. Try again." : "Enter the test mode code.")
            }
            #endif
        }
    }

    #if DEBUG
    private func registerVersionTap() {
        guard !testMode.isUnlocked else { return }
        versionTaps += 1
        guard versionTaps >= 7 else { return }
        versionTaps = 0
        codeWasWrong = false
        askingForCode = true
    }
    #endif
}

extension Permissions {
    var locationDescription: String {
        switch location {
        case .authorizedAlways: return isPrecise ? "Always" : "Always, approximate"
        case .authorizedWhenInUse: return "While using the app"
        case .denied: return "Off"
        case .restricted: return "Restricted"
        case .notDetermined: return "Not asked"
        @unknown default: return "Unknown"
        }
    }

    var motionDescription: String {
        guard MotionMonitor.isAvailable else { return "Not available" }
        switch motion {
        case .authorized: return "On"
        case .denied: return "Off"
        case .restricted: return "Restricted"
        case .notDetermined: return "Not asked"
        @unknown default: return "Unknown"
        }
    }
}

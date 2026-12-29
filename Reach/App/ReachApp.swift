import SwiftUI
import SwiftData

@main
struct ReachApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    private let services = AppServices.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(services.recorder)
                .environment(services.coverage)
                .environment(services.permissions)
            #if DEBUG
                .environment(services.testMode)
            #endif
        }
        .modelContainer(services.container)
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                services.permissions.refresh()
                services.recorder.startIfAuthorized()
            case .background:
                services.recorder.flush()
            default:
                break
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // iOS relaunches the app in the background for geofence exits, visits and
        // significant location changes. Recording has to resume here, before (and
        // often without) any UI.
        let services = AppServices.shared
        // Said once, from what iOS actually reported: whether this was a
        // relaunch for a location event or somebody opening the app, how
        // long ago the app was last alive, and what it was doing then.
        // Guessing at any of that is how a silent stop gets written down
        // as something that did not happen.
        services.recorder.log(
            "launch",
            services.recorder.life.reportOnLaunch(
                openedByLocationEvent: launchOptions?[.location] != nil),
            important: true)
        services.recorder.askWhyItEndedLastTime()
        services.store.pruneLog(olderThan: Date().addingTimeInterval(-14 * 24 * 3600))
        services.recorder.startIfAuthorized()
        #if DEBUG
        services.testMode.applyFromLaunchArgument()
        #endif
        return true
    }
}

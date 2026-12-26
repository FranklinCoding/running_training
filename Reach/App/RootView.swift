import SwiftUI

struct RootView: View {
    @AppStorage("onboardingComplete") private var onboardingComplete = false
    @Environment(LocationRecorder.self) private var recorder
    #if DEBUG
    @Environment(TestModeController.self) private var testMode
    #endif

    var body: some View {
        #if DEBUG
        // Launched with `-designPreview enamel-map`, the app opens straight
        // into one Stage 2 screen and nothing else: no tab bar, no harness
        // chrome, so a screenshot shows only the design. Debug builds only,
        // and only when that argument is passed.
        if let request = DesignPreviewRequest.fromDefaults() {
            DesignPreviewStandalone(request: request)
        } else {
            tabs
        }
        #else
        tabs
        #endif
    }

    /// The walked lines, held here rather than rebuilt per screen: it owns
    /// the overlay MapKit is drawing, and the tiles already drawn go with
    /// it if it is replaced.
    @State private var routes = WalkedRoutes(container: AppServices.shared.container,
                                             store: AppServices.shared.store)

    private var tabs: some View {
        EnamelApp(routes: routes)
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

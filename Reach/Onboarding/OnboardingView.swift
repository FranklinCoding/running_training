import SwiftUI

/// First-run explanation and permission requests. App Review checks that
/// Always location is clearly justified before it's requested, so the
/// "why" comes before every prompt.
struct OnboardingView: View {
    @Environment(Permissions.self) private var permissions
    let onFinish: () -> Void
    @State private var step = Step.welcome

    enum Step: Int, CaseIterable {
        case welcome, location, motion, privacy
    }

    var body: some View {
        // Drawn in Enamel. Every word of the explanations is the same: they
        // are the reason the iOS prompts make sense, and a new look is no
        // reason to lose them.
        EnamelOnboardingPage(step: enamelStep,
                             page: step.rawValue + 1,
                             pages: Step.allCases.count,
                             primary: primaryTitle,
                             secondary: secondaryTitle,
                             onPrimary: primaryAction,
                             onSecondary: advance)
        .onChange(of: permissions.location) { _, _ in
            if step == .location, permissions.hasAlways { advance() }
        }
        .onChange(of: permissions.motion) { _, _ in
            if step == .motion, permissions.isMotionDecided { advance() }
        }
        .interactiveDismissDisabled()
    }

    private var enamelStep: EnamelOnboardingPage.Step {
        switch step {
        case .welcome: return .welcome
        case .location: return .location
        case .motion: return .motion
        case .privacy: return .privacy
        }
    }

    // MARK: Content

    private var primaryTitle: String {
        switch step {
        case .welcome: return "Continue"
        case .location:
            if permissions.hasAlways { return "Continue" }
            if permissions.isLocationBlocked { return "Open Settings" }
            if permissions.hasAnyLocation { return "Change to Always" }
            return "Allow location access"
        case .motion:
            return permissions.isMotionDecided ? "Continue" : "Allow motion access"
        case .privacy: return "Start exploring"
        }
    }

    private var secondaryTitle: String? {
        switch step {
        case .location where !permissions.hasAlways: return "Not now"
        case .motion where !permissions.isMotionDecided: return "Not now"
        default: return nil
        }
    }

    // MARK: Actions

    private func primaryAction() {
        switch step {
        case .location where !permissions.hasAlways:
            permissions.requestLocation()
        case .motion where !permissions.isMotionDecided:
            permissions.requestMotion()
        default:
            advance()
        }
    }

    private func advance() {
        guard let next = Step(rawValue: step.rawValue + 1) else {
            onFinish()
            return
        }
        withAnimation { step = next }
    }
}

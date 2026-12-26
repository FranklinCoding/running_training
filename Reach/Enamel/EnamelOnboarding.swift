import SwiftUI

private let palette = Palette.enamel
private let direction = DesignDirection.enamel

// MARK: Onboarding

/// The four pages before the map, restyled as signs.
///
/// Every word of the Always-location and Motion explanations is kept: they
/// are the reason the permission prompts make sense, and nothing about the
/// look is worth losing them for. What changes is the frame — a sign with
/// the page's title on it, a painted rule under it, and the two buttons as
/// plates instead of a tinted capsule and a grey link.
struct EnamelOnboardingPage: View {
    enum Step: String, CaseIterable, Identifiable {
        case welcome, location, motion, privacy
        var id: String { rawValue }
    }

    let step: Step
    /// 1 to 4, shown as painted studs rather than dots.
    var page: Int = 1
    var pages: Int = 4
    var primary: String = "Continue"
    var secondary: String?
    var onPrimary: (() -> Void)?
    var onSecondary: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    plate
                    ForEach(Array(Self.paragraphs(step).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(ReachFont.body(17))
                            .foregroundStyle(palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 16)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 24)
            }
            Spacer(minLength: 0)
            studs
            buttons
        }
        .background(palette.canvas)
    }

    private var plate: some View {
        EnamelPlate(corner: 10) {
            Text(Self.title(step))
                .font(ReachFont.display(direction, size: 30, relativeTo: .largeTitle))
                .foregroundStyle(palette.inkOnSurface)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Four studs, the current one painted. Not dots under a carousel:
    /// they look like the fixings on a sign, and the filled one is also
    /// wider, so it is never colour alone.
    private var studs: some View {
        HStack(spacing: 8) {
            ForEach(1...pages, id: \.self) { index in
                Capsule()
                    .fill(index == page ? palette.signature : palette.hairline)
                    .frame(width: index == page ? 22 : 8, height: 8)
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 14)
        .accessibilityElement()
        .accessibilityLabel("Page \(page) of \(pages)")
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            Button { onPrimary?() } label: {
                EnamelPlate(fill: palette.surface, corner: 8) {
                    Text(primary.uppercased())
                        .font(ReachFont.label(direction, size: 14))
                        .tracking(1.8)
                        .foregroundStyle(palette.inkOnSurface)
                        .padding(.vertical, 17)
                        .frame(maxWidth: .infinity)
                }
                .modifier(SinkOnPress())
            }
            .buttonStyle(SignPress())

            if let secondary {
                Button { onSecondary?() } label: {
                    Text(secondary)
                        .font(ReachFont.body(16))
                        .foregroundStyle(palette.inkDim)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 10)
    }

    static func title(_ step: Step) -> String {
        switch step {
        case .welcome: return "See how much of New York you've explored"
        case .location: return "Location, all the time"
        case .motion: return "Motion & Fitness"
        case .privacy: return "Your map stays yours"
        }
    }

    static func paragraphs(_ step: Step) -> [String] {
        switch step {
        case .welcome:
            return [
                "Reach quietly records where you go and paints it onto a map of the city, so you can see the streets you know and the blank spots you haven't been to yet.",
                "Carry your phone as usual. There's nothing to start or stop.",
            ]
        case .location:
            return [
                "To fill in your map without you opening the app, Reach needs to use your location in the background. iOS calls this \"Always\" access.",
                "Choose \"Allow While Using App\" first. iOS will then ask whether to \"Change to Always Allow\". Choose that too.",
                "To save battery, Reach turns GPS off whenever you're standing still and only turns it back on when you move.",
                "With \"While Using\" only, your map only fills in while Reach is open on screen.",
            ]
        case .motion:
            return [
                "Motion data lets Reach tell walking from riding, and notice when you've stopped so it can switch GPS off sooner.",
                "It's processed on your iPhone and never leaves it.",
            ]
        case .privacy:
            return [
                "Reach has no account, no servers and no analytics. Your location history is never sent to us or anyone else.",
                "It's stored on this iPhone, and included in your iPhone's own encrypted backups so it survives moving to a new phone.",
                "You can pause recording at any time from Settings.",
            ]
        }
    }
}

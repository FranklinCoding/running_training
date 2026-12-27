import ReachCore
import SwiftUI

// MARK: - Enamel
//
// Idea: the streets you've walked, painted on a sign.
//
// Chosen at the end of Stage 2 and now the app's own look, so nothing in
// this folder is behind `#if DEBUG` any more. The preview harness that
// compared it against the others still is, in Design/.
//
// New York labels itself in white-on-green enamel: Overpass is the open
// descendant of the Highway Gothic those plates were cut in. Explored ground
// is a solid painted plate with a keyline, so a screenshot reads as a sign
// even with the words removed. The one accent is bus-stop yellow, and it
// means one thing only: something new.

private let palette = Palette.enamel
private let direction = DesignDirection.enamel

/// Darkens a plate while it is held down, reading the state the button style
/// put in the environment.
struct SinkOnPress: ViewModifier {
    @Environment(\.signIsPressed) private var pressed

    func body(content: Content) -> some View {
        content.overlay {
            Rectangle()
                .fill(.black.opacity(pressed ? 0.16 : 0))
                .allowsHitTesting(false)
        }
    }
}

/// How much of the bottom of the map the readout covers, so MapKit can move
/// its own logo and Legal link clear of it.
private struct BottomBarHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// A sign plate: painted field, keyline set in from the edge, standing a
/// little off the page the way a bolted sign stands off a wall.
struct EnamelPlate<Content: View>: View {
    var fill: Color = palette.surface
    var keyline: Color = .white.opacity(0.92)
    var corner: CGFloat = 8
    /// Set while the plate is being pressed: it sinks towards the page.
    var pressed: Bool = false
    @ViewBuilder var content: Content

    var body: some View {
        content
            .background(fill, in: RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: corner - 3, style: .continuous)
                    .inset(by: 5)
                    .strokeBorder(keyline, lineWidth: 1.5)
            }
            // Pressed, the top edge darkens and the shadow collapses, which
            // is what metal does when you push it into its fixing.
            .overlay {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(.black.opacity(pressed ? 0.14 : 0))
                    .blendMode(.plusDarker)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(pressed ? 0.10 : 0.22),
                    radius: pressed ? 1.5 : 5,
                    y: pressed ? 0.5 : 2.5)
            .scaleEffect(pressed ? 0.975 : 1)
            .animation(.spring(response: 0.18, dampingFraction: 0.62), value: pressed)
    }
}

/// Buttons made of sign plates: they go down on touch, not on release, with
/// a sharp little knock to match.
struct SignPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.signIsPressed, configuration.isPressed)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.18, dampingFraction: 0.62), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed { Haptics.play(.sign) }
            }
    }
}

private struct SignIsPressedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var signIsPressed: Bool {
        get { self[SignIsPressedKey.self] }
        set { self[SignIsPressedKey.self] = newValue }
    }
}

// MARK: The rail

/// Where the direction's navigation lives. Three plates bolted together
/// like a sign post; no system tab bar anywhere.
enum EnamelSection: String, CaseIterable, Identifiable {
    case map, boroughs, you

    var id: String { rawValue }

    var name: String {
        switch self {
        case .map: return "Map"
        case .boroughs: return "Boroughs"
        case .you: return "You"
        }
    }

    /// What the rail says. Four letters, because that is what fits on a
    /// plate this size at every text setting — and because BORO is what
    /// the city itself writes on a sign.
    var shortName: String {
        switch self {
        case .map: return "MAP"
        case .boroughs: return "BORO"
        case .you: return "YOU"
        }
    }
}

struct EnamelRail: View {
    @Binding var section: EnamelSection
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var railWidth: CGFloat = 52
    @ScaledMetric(relativeTo: .caption) private var railHeight: CGFloat = 46

    var body: some View {
        let lying = typeSize.isAccessibilitySize
        let layout = lying ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return layout {
            ForEach(EnamelSection.allCases) { item in
                let active = item == section
                Button {
                    Haptics.play(.tap)
                    section = item
                } label: {
                    Text(item.shortName)
                        .font(ReachFont.label(direction, size: 11))
                        .tracking(1.1)
                        // Reverse-cut, the way a sign shop marks the one
                        // you are on. Yellow is not available for this: it
                        // means new ground and nothing else.
                        .foregroundStyle(active ? palette.surface : palette.inkOnSurface)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, lying ? 14 : 0)
                        .frame(width: lying ? nil : railWidth, height: railHeight)
                        .background(active ? Color(hex: 0xF4F1E8) : palette.surface)
                        .modifier(SinkOnPress())
                }
                .buttonStyle(SignPress())
                .accessibilityLabel(item.name)
                .accessibilityAddTraits(active ? [.isSelected] : [])
                if item != EnamelSection.allCases.last {
                    // Pinned across the join: a divider free to grow would
                    // stretch the rail and the keyline would miss the plates.
                    Rectangle().fill(.white.opacity(0.35))
                        .frame(width: lying ? 1 : railWidth, height: lying ? railHeight : 1)
                }
            }
        }
        .fixedSize()
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.white.opacity(0.9), lineWidth: 1.5)
        }
        .compactControl()
    }
}

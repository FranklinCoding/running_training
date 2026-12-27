// Enamel's colours, type and the small pieces every screen is built from.
//
// Stage 2 compared three directions behind `#if DEBUG` so a Release binary
// stayed byte for byte the app already on the phone. Enamel won, so this is
// the app's own look now and ships. The harness that compared them is still
// debug-only, in Design/.
import ReachCore
import SwiftUI
import UIKit

// MARK: - Colour helpers

extension Color {
    /// One value for light mode, one for dark. The brief asks for the two to
    /// be designed separately rather than one derived from the other.
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }

    init(hex: UInt32) {
        self.init(uiColor: UIColor(hex: hex))
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: 1)
    }
}

// MARK: - The direction

/// Stage 2 showed three. Enamel was chosen; Countdown and Atlas are gone.
/// The type stays because every screen is written against it, and because
/// the next direction, if there ever is one, starts here.
enum DesignDirection: String, CaseIterable, Identifiable, Sendable {
    /// Sign shop: the city labels itself.
    case enamel

    var id: String { rawValue }

    var name: String {
        switch self {
        case .enamel: return "Enamel"
        }
    }

    var idea: String {
        switch self {
        case .enamel: return "The streets you've walked, painted on a sign."
        }
    }

    var palette: Palette {
        switch self {
        case .enamel: return .enamel
        }
    }

    var displayFont: String {
        switch self {
        case .enamel: return "Overpass"
        }
    }
}

// MARK: - Palette

/// A small palette with jobs, per the brief: one signature colour, one
/// support, neutrals tinted to match, and the five borough colours, which are
/// shared across all three directions so a borough always reads the same.
struct Palette {
    /// Behind everything.
    var canvas: Color
    /// A raised surface: a sign plate, the board, a paper panel.
    var surface: Color
    /// Text on `canvas`.
    var ink: Color
    /// Quieter text.
    var inkDim: Color
    /// Text on `surface`.
    var inkOnSurface: Color
    var inkOnSurfaceDim: Color
    /// The one colour the direction is built from.
    var signature: Color
    /// Used for one job only: something new.
    var support: Color
    /// Rules and keylines.
    var hairline: Color
    /// Recording, stopped.
    var live: Color
    var stopped: Color

    static let enamel = Palette(
        canvas: Color(light: 0xF2EFE6, dark: 0x0B100E),
        surface: Color(light: 0x0E4A38, dark: 0x0E4A38),
        ink: Color(light: 0x14201C, dark: 0xECE8DC),
        inkDim: Color(light: 0x5D6B64, dark: 0x8A978F),
        inkOnSurface: Color(hex: 0xFFFFFF),
        inkOnSurfaceDim: Color(hex: 0xA9D3C3),
        signature: Color(light: 0x0E4A38, dark: 0x3FA07B),
        support: Color(light: 0xE0A106, dark: 0xF2B705),
        hairline: Color(light: 0xCFC9B8, dark: 0x27312C),
        live: Color(light: 0x1F7A4D, dark: 0x4FC98B),
        stopped: Color(light: 0x9A4B30, dark: 0xD67A58))

}

// MARK: - Borough colours

/// One colour per borough, never used on its own: a borough always carries
/// its name or its initials too, so the colour is a help and never the
/// only thing carrying the meaning.
///
/// Nothing shows these yet. Working out which borough a hexagon is in
/// needs real boundaries, and Stage 3 has not laid them; they are kept
/// because they are part of the direction and that is the stage they
/// belong to.
enum BoroughColor {
    static func color(for boroughID: String) -> Color {
        switch boroughID {
        case "manhattan": return Color(light: 0xC2552B, dark: 0xE0794F)
        case "brooklyn": return Color(light: 0x24705A, dark: 0x45A585)
        case "queens": return Color(light: 0xB07D16, dark: 0xD8A63A)
        case "bronx": return Color(light: 0x2F5F9E, dark: 0x5B92D6)
        case "staten-island": return Color(light: 0x6F4A8E, dark: 0xA07CC0)
        default: return Color(light: 0x5D6B64, dark: 0x8A978F)
        }
    }
}

// MARK: - Type

/// Display faces, each licensed under the SIL Open Font License; the licences
/// are in `docs/licenses/`. Registered at runtime rather than through
/// `UIAppFonts` so the app does not care where in the bundle they land.
enum ReachFont {
    private static let registered: Bool = {
        let bundle = Bundle.main
        var urls = bundle.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? []
        urls += bundle.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? []
        for url in Set(urls) {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return true
    }()

    /// Big numbers and titles.
    static func display(_ direction: DesignDirection, size: CGFloat,
                        bold: Bool = true, relativeTo style: Font.TextStyle = .largeTitle) -> Font {
        font(named: direction.displayFont + (bold ? "-Bold" : "-Regular"),
             size: size, relativeTo: style, tabularFigures: true)
    }

    /// Reading text is the system font in every direction. The brief asks for
    /// a display face with character and the system face for prose.
    static func body(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    /// Small all-caps labels, tracked out.
    static func label(_ direction: DesignDirection, size: CGFloat) -> Font {
        font(named: direction.displayFont + "-Bold", size: size, relativeTo: .caption, tabularFigures: true)
    }

    private static func font(named name: String, size: CGFloat,
                             relativeTo style: Font.TextStyle, tabularFigures: Bool) -> Font {
        _ = registered
        var descriptor = UIFontDescriptor(name: name, size: size)
        if tabularFigures {
            // Digits that change must not jump around. `monospacedDigit()`
            // only works on the system font, so ask the face for its tabular
            // figures directly.
            descriptor = descriptor.addingAttributes([
                .featureSettings: [[UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
                                    UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector]]
            ])
        }
        let base = UIFont(descriptor: descriptor, size: size)
        let scaled = UIFontMetrics(forTextStyle: style.uiStyle).scaledFont(for: base)
        return Font(scaled as CTFont)
    }
}

extension Font.TextStyle {
    var uiStyle: UIFont.TextStyle {
        switch self {
        case .largeTitle: return .largeTitle
        case .title: return .title1
        case .title2: return .title2
        case .title3: return .title3
        case .headline: return .headline
        case .subheadline: return .subheadline
        case .callout: return .callout
        case .footnote: return .footnote
        case .caption: return .caption1
        case .caption2: return .caption2
        default: return .body
        }
    }
}

// MARK: - Touch

/// Buttons respond on touch-down, not on release, with a spring and a haptic.
struct PressStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    var haptic: Haptics.Event = .tap

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.6), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed { Haptics.play(haptic) }
            }
    }
}

enum Haptics {
    enum Event {
        /// Anything you tapped on purpose.
        case tap
        /// One new hexagon filled in.
        case newHexagon
        /// A Street Name unlocked. Heavier, and rarer.
        case newTitle
        /// A sign plate going down under your thumb: short and hard.
        case sign
    }

    static func play(_ event: Event) {
        switch event {
        case .tap:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .newHexagon:
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.7)
        case .newTitle:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .sign:
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        }
    }
}

// MARK: - Dynamic Type

extension View {
    /// A hero numeral is already the biggest thing on the screen, and it is
    /// repeated in the label beside it, so it stops growing at the largest
    /// non-accessibility size rather than pushing everything else off.
    func heroNumeral() -> some View {
        dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// Small fixed controls — a three-letter tab, a stamp — grow, but not
    /// without limit.
    func compactControl() -> some View {
        dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

// MARK: - Formatting

enum Figures {
    /// Two decimals below 10%, one above, so small progress still moves.
    /// Two decimals below 10%, one above. A kilometre of walking is about
    /// 28 hexagons, which is a few hundredths of a percent of a borough,
    /// and rounding that to one decimal would show every early walk as
    /// nothing at all.
    static func percent(_ fraction: Double) -> String {
        let value = fraction * 100
        // Below a hundredth there is no honest way to write it in two
        // decimals, and "0.00" for ground somebody actually walked is the
        // one answer that is wrong. Say it is small instead of saying it
        // is nothing.
        if value > 0, value < 0.005 { return "<0.01" }
        return String(format: value < 10 ? "%.2f" : "%.1f", value)
    }

    static func count(_ value: Int) -> String {
        value.formatted(.number.grouping(.automatic))
    }

    /// An explored area in whatever the phone's region uses, as the number
    /// and its symbol. Square miles in the US and the UK, square kilometres
    /// elsewhere; the store is metres either way.
    static func area(squareMetres: Double) -> (value: String, symbol: String) {
        let (value, symbol) = Units.area(squareMetres: squareMetres)
        return (String(format: value < 100 ? "%.2f" : "%.1f", value), symbol)
    }

    /// A piece of ground in whichever unit does not round it away: "3.2
    /// acres" for a walk, "53.7 mi²" for a borough. One phrase, because
    /// the unit is part of the answer rather than a column heading.
    static func ground(squareMetres: Double, uppercased: Bool = false) -> String {
        let small = Units.isSmall(squareMetres: squareMetres)
        let (value, symbol) = small ? Units.smallArea(squareMetres: squareMetres)
                                    : Units.area(squareMetres: squareMetres)
        // Acres are a coarse unit and a second decimal on them is noise;
        // square miles need both, because a borough's share of one walk
        // lives in the hundredths.
        let number = String(format: small && value >= 10 ? "%.1f"
                                  : value < 100 ? "%.2f" : "%.1f", value)
        return "\(number) \(uppercased ? symbol : symbol.lowercased())"
    }

    /// The symbol alone, for a column of figures that share one.
    static var areaSymbol: String { Units.area(squareMetres: 1).symbol }

    /// "1.9 MI NORTH-WEST".
    static func distance(metres: Double) -> String {
        let (value, symbol) = Units.distance(metres: metres)
        let number = Units.isWholeNumber(symbol: symbol)
            ? String(format: "%.0f", value)
            : String(format: value < 10 ? "%.1f" : "%.0f", value)
        return "\(number) \(symbol)"
    }
}

// Stage 2 of the design brief: three directions to choose between.
//
// Debug builds only until one wins. Nothing here is reachable from the
// shipping app, so a Release binary is byte-for-byte the app you already have
// on your phone. When a direction is picked, the other two files go and this
// one loses the `#if DEBUG`.
#if DEBUG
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

// MARK: - The three directions

enum DesignDirection: String, CaseIterable, Identifiable, Sendable {
    /// Sign shop: the city labels itself.
    case enamel
    /// Transit information design: your city as an arrivals board.
    case countdown
    /// Folded paper: a map sheet you fill in by walking.
    case atlas

    var id: String { rawValue }

    var name: String {
        switch self {
        case .enamel: return "Enamel"
        case .countdown: return "Countdown"
        case .atlas: return "Atlas"
        }
    }

    var idea: String {
        switch self {
        case .enamel: return "The streets you've walked, painted on a sign."
        case .countdown: return "The city as an arrivals board: every number a readout."
        case .atlas: return "A paper map sheet you fill in by walking."
        }
    }

    var palette: Palette {
        switch self {
        case .enamel: return .enamel
        case .countdown: return .countdown
        case .atlas: return .atlas
        }
    }

    var displayFont: String {
        switch self {
        case .enamel: return "Overpass"
        case .countdown: return "IBMPlexMono"
        case .atlas: return "ZillaSlab"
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

    static let countdown = Palette(
        canvas: Color(light: 0xE9EAEC, dark: 0x08090B),
        // The board is dark in both modes. A departure board does not have a
        // light mode; the chrome around it does.
        surface: Color(hex: 0x0A0B0D),
        ink: Color(light: 0x0A0B0D, dark: 0xF1F3F6),
        inkDim: Color(light: 0x5C626B, dark: 0x858B95),
        inkOnSurface: Color(hex: 0xF1F3F6),
        inkOnSurfaceDim: Color(hex: 0x7B818B),
        signature: Color(hex: 0xFFB000),
        support: Color(hex: 0x39D98A),
        hairline: Color(light: 0xC9CCD2, dark: 0x23262C),
        live: Color(hex: 0x39D98A),
        stopped: Color(hex: 0xFF5F57))

    static let atlas = Palette(
        canvas: Color(light: 0xF0E7D4, dark: 0x141821),
        surface: Color(light: 0xE6DAC1, dark: 0x1C222D),
        ink: Color(light: 0x1C1A16, dark: 0xE9E1CF),
        inkDim: Color(light: 0x6B6252, dark: 0x9A9281),
        inkOnSurface: Color(light: 0x1C1A16, dark: 0xE9E1CF),
        inkOnSurfaceDim: Color(light: 0x6B6252, dark: 0x9A9281),
        signature: Color(light: 0xB23A2B, dark: 0xD1543F),
        support: Color(light: 0xA8762C, dark: 0xC99A4A),
        hairline: Color(light: 0xC6B99C, dark: 0x2E3542),
        live: Color(light: 0x3F6B4E, dark: 0x6FA880),
        stopped: Color(light: 0x8A5A2B, dark: 0xB08A5A))
}

// MARK: - Borough colours

/// One colour per borough, used the same way in every direction and never on
/// its own: a borough always carries its name or its initials too.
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
    static func percent(_ fraction: Double) -> String {
        let value = fraction * 100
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

    /// "1.9 MI NORTH-WEST".
    static func distance(metres: Double) -> String {
        let (value, symbol) = Units.distance(metres: metres)
        let number = Units.isWholeNumber(symbol: symbol)
            ? String(format: "%.0f", value)
            : String(format: value < 10 ? "%.1f" : "%.0f", value)
        return "\(number) \(symbol)"
    }
}
#endif

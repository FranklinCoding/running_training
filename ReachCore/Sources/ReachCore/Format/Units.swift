import Foundation

/// Distances and areas in whatever the phone's region actually uses.
///
/// Reach is a New York app, so most people will see miles; someone whose
/// phone is set to a metric region sees kilometres. Nothing is stored in
/// these units — the database is metres and hexagons — so changing region
/// changes only what is printed.
public enum Units {
    public enum System: Sendable {
        case imperial
        case metric
    }

    /// The United States and the United Kingdom both walk in miles. The UK
    /// is metric for most things but not for distance travelled, and square
    /// miles are what its newspapers print, so both get the same treatment.
    public static func system(for locale: Locale = .current) -> System {
        switch locale.measurementSystem {
        case .us, .uk: return .imperial
        default: return .metric
        }
    }

    private static let metresPerMile = 1609.344
    private static let squareMetresPerSquareMile = 2_589_988.110336

    // MARK: Area

    /// An explored area, as a number and the symbol to print after it.
    ///
    /// The number is deliberately not rounded here: how many decimals to
    /// show is a layout decision, and the hero number on the map wants two
    /// while a line of body text wants one.
    public static func area(squareMetres: Double,
                            locale: Locale = .current) -> (value: Double, symbol: String) {
        switch system(for: locale) {
        case .imperial: return (squareMetres / squareMetresPerSquareMile, "MI²")
        case .metric: return (squareMetres / 1_000_000, "KM²")
        }
    }

    // MARK: Distance

    /// A distance to somewhere, as a number and a symbol.
    ///
    /// Under a quarter of a mile, or 400 metres, it is printed in feet or
    /// metres instead: "0.04 mi away" is no use to anyone standing on a
    /// street corner.
    public static func distance(metres: Double,
                                locale: Locale = .current) -> (value: Double, symbol: String) {
        switch system(for: locale) {
        case .imperial:
            if metres < metresPerMile / 4 {
                return ((metres / 0.3048).rounded(), "FT")
            }
            return (metres / metresPerMile, "MI")
        case .metric:
            if metres < 400 {
                return (metres.rounded(), "M")
            }
            return (metres / 1000, "KM")
        }
    }

    /// True when a distance is printed as a whole number, so a caller knows
    /// not to put a decimal place on it.
    public static func isWholeNumber(symbol: String) -> Bool {
        symbol == "FT" || symbol == "M"
    }
}

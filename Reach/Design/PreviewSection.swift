// Which screen the design preview is showing. Harness only.
#if DEBUG
/// The three places a direction has to get you to. Stage 3 and 4 fill the
/// last two in; for now the preview only draws Map and Boroughs.
enum PreviewSection: String, CaseIterable, Identifiable {
    case map, boroughs, you, settings, onboarding

    var id: String { rawValue }

    var name: String {
        switch self {
        case .map: return "Map"
        case .boroughs: return "Boroughs"
        case .you: return "You"
        case .settings: return "Settings"
        case .onboarding: return "Onboarding"
        }
    }

    var shortName: String {
        switch self {
        case .map: return "MAP"
        case .boroughs: return "BORO"
        case .you: return "YOU"
        case .settings: return "SET"
        case .onboarding: return "INTRO"
        }
    }

    /// The three the rail carries. Settings lives behind You, and
    /// onboarding is only ever seen once.
    static let railStops: [PreviewSection] = [.map, .boroughs, .you]
}
#endif

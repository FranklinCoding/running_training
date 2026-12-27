import Foundation

/// What a way is, which decides how wide it opens and how a trace is allowed
/// to behave on it.
enum WayKind: UInt8, CaseIterable {
    /// A sidewalk, mapped as its own line beside the road. Most of New York's
    /// walkable network is these, imported from the city's own data.
    case sidewalk = 0
    /// A crossing from one side to the other.
    case crossing = 1
    /// A path through a park, a boardwalk, a trail.
    case path = 2
    /// Stairs.
    case steps = 3
    /// A plaza, a pedestrianised street, a wide open paved place.
    case plaza = 4
    /// A small street: residential, service, living street.
    case smallStreet = 5
    /// A through street: tertiary and secondary.
    case street = 6
    /// A big avenue: primary.
    case avenue = 7

    /// How wide the fog opens, in metres, end to end.
    ///
    /// A street opens from building front to building front, because that is
    /// what you see when you walk down it: you do not experience one side of
    /// Fifth Avenue. These are right-of-way widths, which in New York are a
    /// matter of record — 60 feet for a side street, 100 for most avenues —
    /// and not of guesswork. A path opens a little wider than the path, so it
    /// reads as a path and not as a road.
    var openedWidth: Double {
        switch self {
        case .sidewalk, .crossing, .smallStreet: return 18.3  // 60 ft
        case .street: return 24.4                             // 80 ft
        case .avenue: return 30.5                             // 100 ft
        case .plaza: return 22
        case .path: return 8
        case .steps: return 6
        }
    }

    /// Whether this way bounds a block. Sidewalks and crossings do not: they
    /// belong to a street that already does.
    var isRoad: Bool {
        switch self {
        case .smallStreet, .street, .avenue, .plaza: return true
        default: return false
        }
    }

    /// How far a fix is allowed to sit from this way before the match starts
    /// doubting it. Wider for the big streets, where the way is the middle of
    /// a hundred feet of roadway and the walker is at its edge.
    var matchTolerance: Double {
        switch self {
        case .avenue: return 28
        case .street: return 24
        case .smallStreet, .plaza: return 20
        default: return 18
        }
    }
}

struct Way {
    var id: Int64
    var nodes: [Int64]
    var kind: WayKind
    var name: String?
    var isBridge: Bool
    var isArea: Bool
}

extension WayKind {
    /// Reads the kind off the OSM tags.
    ///
    /// Order matters: `footway=sidewalk` is a sidewalk before it is a footway,
    /// and `highway=steps` is stairs whatever else it says.
    static func of(_ tags: [String: String]) -> WayKind? {
        guard let highway = tags["highway"] else { return nil }
        switch highway {
        case "steps": return .steps
        case "pedestrian": return .plaza
        case "footway", "corridor":
            switch tags["footway"] {
            case "sidewalk": return .sidewalk
            case "crossing": return .crossing
            case "traffic_island": return .crossing
            default:
                // A footway tagged as an area is a plaza drawn as a shape.
                return tags["area"] == "yes" ? .plaza : .path
            }
        case "path", "track", "bridleway", "cycleway": return .path
        case "residential", "living_street", "service", "unclassified", "road", "busway":
            return .smallStreet
        case "tertiary", "tertiary_link", "secondary", "secondary_link": return .street
        case "primary", "primary_link": return .avenue
        default: return nil
        }
    }
}

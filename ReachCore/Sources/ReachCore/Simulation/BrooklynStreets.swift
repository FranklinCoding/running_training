// Test walks that follow real streets. Debug builds only.
#if DEBUG
import Foundation

/// A handful of walks that go where a person could actually walk.
///
/// The generated presets lay walks on an invented grid. That is fine for
/// volume, but it cuts straight through blocks and buildings, so judging
/// how an explored layer reads — whether a ribbon looks like streets or
/// like a stain, whether an opening in a veil follows anything — is
/// judging it on walks nobody could take.
///
/// These legs are real pavement in Park Slope, Prospect Heights and Fort
/// Greene. They were fitted once, on a Mac, by asking Maps to walk between
/// the corners and keeping a point every forty metres; the coordinates are
/// written down here as plain numbers. Nothing in the app asks anything of
/// the network, then or now, and none of this is recorded data.
public enum BrooklynStreets {
    private static func at(_ latitude: Double, _ longitude: Double) -> GeoCoordinate {
        GeoCoordinate(latitude: latitude, longitude: longitude)
    }

    // MARK: Legs

    /// 1095 m.
    static let easternParkway: [GeoCoordinate] = [
        at(40.67266, -73.97007),
        at(40.67258, -73.96940),
        at(40.67273, -73.96889),
        at(40.67295, -73.96834),
        at(40.67290, -73.96770),
        at(40.67271, -73.96670),
        at(40.67256, -73.96606),
        at(40.67240, -73.96547),
        at(40.67204, -73.96432),
        at(40.67193, -73.96344),
        at(40.67149, -73.96130),
        at(40.67080, -73.95800),
    ]

    /// 1897 m.
    static let ppwDown: [GeoCoordinate] = [
        at(40.67266, -73.97007),
        at(40.67235, -73.97053),
        at(40.67176, -73.97095),
        at(40.67064, -73.97183),
        at(40.66943, -73.97284),
        at(40.66582, -73.97585),
        at(40.66456, -73.97690),
        at(40.66160, -73.97937),
        at(40.66217, -73.98055),
        at(40.66274, -73.98174),
        at(40.66184, -73.98248),
        at(40.66131, -73.98292),
    ]

    /// 872 m.
    static let ninthStreet: [GeoCoordinate] = [
        at(40.66131, -73.98292),
        at(40.66455, -73.98022),
        at(40.66496, -73.98108),
        at(40.66671, -73.98468),
    ]

    /// 1628 m.
    static let seventhUp: [GeoCoordinate] = [
        at(40.66671, -73.98468),
        at(40.66713, -73.98469),
        at(40.67105, -73.98143),
        at(40.67417, -73.97883),
        at(40.67461, -73.97851),
        at(40.67544, -73.97796),
        at(40.67644, -73.97726),
        at(40.67699, -73.97692),
        at(40.67807, -73.97618),
        at(40.67868, -73.97775),
    ]

    /// 725 m.
    static let flatbushUp: [GeoCoordinate] = [
        at(40.67868, -73.97775),
        at(40.67902, -73.97861),
        at(40.68027, -73.97785),
        at(40.68064, -73.97761),
        at(40.68251, -73.97633),
        at(40.68316, -73.97680),
        at(40.68346, -73.97632),
        at(40.68371, -73.97653),
    ]

    /// 899 m.
    static let atlanticEast: [GeoCoordinate] = [
        at(40.68371, -73.97653),
        at(40.68370, -73.97602),
        at(40.68314, -73.97368),
        at(40.68292, -73.97261),
        at(40.68273, -73.97182),
        at(40.68208, -73.96870),
        at(40.68301, -73.96884),
        at(40.68339, -73.96896),
        at(40.68380, -73.96903),
    ]

    /// 1592 m.
    static let vanderbiltDown: [GeoCoordinate] = [
        at(40.68380, -73.96903),
        at(40.68339, -73.96896),
        at(40.68301, -73.96884),
        at(40.68242, -73.96872),
        at(40.68205, -73.96855),
        at(40.68184, -73.96757),
        at(40.68137, -73.96753),
        at(40.67862, -73.96852),
        at(40.67761, -73.96884),
        at(40.67718, -73.96903),
        at(40.67537, -73.96968),
        at(40.67510, -73.96930),
        at(40.67472, -73.96899),
        at(40.67430, -73.96879),
        at(40.67372, -73.96870),
        at(40.67321, -73.96879),
        at(40.67294, -73.96916),
        at(40.67278, -73.96969),
        at(40.67291, -73.97023),
        at(40.67346, -73.97055),
        at(40.67400, -73.97058),
    ]

    /// 182 m.
    static let plazaToGap: [GeoCoordinate] = [
        at(40.67400, -73.97058),
        at(40.67346, -73.97055),
        at(40.67305, -73.97037),
        at(40.67265, -73.97015),
        at(40.67266, -73.97007),
    ]

    /// 1037 m.
    static let flatbushToGap: [GeoCoordinate] = [
        at(40.67868, -73.97775),
        at(40.67778, -73.97542),
        at(40.67652, -73.97226),
        at(40.67624, -73.97177),
        at(40.67489, -73.97080),
        at(40.67435, -73.97061),
        at(40.67385, -73.97070),
        at(40.67326, -73.97045),
        at(40.67265, -73.97042),
        at(40.67266, -73.97007),
    ]


    // MARK: Walks

    /// One walk: a name and the ground it covers.
    public struct Walk: Sendable {
        public let name: String
        public let path: [GeoCoordinate]
    }

    /// Roughly how long a hand-drawn walk is, in metres. Used when the
    /// walk is being rebuilt on the real network: the drawing says where
    /// and how far, the network says exactly which streets.
    public static func length(of walk: Walk) -> Double {
        guard walk.path.count > 1 else { return 0 }
        var total = 0.0
        for index in 1..<walk.path.count {
            total += StreetNetwork.metres(walk.path[index - 1], walk.path[index])
        }
        return total
    }

    /// Out along Eastern Parkway and back the same way, which is what most
    /// walks are: ground already counted, walked again.
    public static let easternParkwayAndBack = Walk(
        name: "Eastern Parkway and back",
        path: easternParkway + easternParkway.reversed())

    /// Down the park's western edge, across Ninth Street, up Seventh
    /// Avenue and home along Flatbush.
    public static let parkSlopeLoop = Walk(
        name: "Park Slope loop",
        path: ppwDown + ninthStreet + seventhUp + flatbushToGap)

    /// Up to the Barclays corner, east along Atlantic, down Vanderbilt.
    public static let barclaysAndBack = Walk(
        name: "Barclays and back",
        path: flatbushToGap.reversed() + flatbushUp + atlanticEast + vanderbiltDown + plazaToGap)

    /// 1.76 km, a shade over a mile: Grand Army Plaza up Flatbush Avenue
    /// to the Barclays corner. An ordinary evening, and the walk "a single
    /// walk" is shown with.
    public static let eveningMile = Walk(
        name: "Evening mile",
        path: flatbushToGap.reversed() + flatbushUp)

    public static let all: [Walk] = [
        easternParkwayAndBack, parkSlopeLoop, barclaysAndBack, eveningMile,
    ]
}
#endif

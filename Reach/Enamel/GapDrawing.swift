import Foundation

/// Whether guessed routes are drawn on the map at all.
///
/// The decision was: draw them, but only once at least 95% of the routes
/// the guesser chooses to fill in are right. On the larger test — 147 cuts
/// of 1 to 10 minutes across five walks and six seeds, plus 18 straight
/// avenue gaps of 3 to 8 blocks — it fills 23 and gets 20 of them mostly
/// right. That is 87%, and the average route is 94.7% on the right ground.
/// Close, and not 95%, so this stays off.
///
/// Everything behind it is built and tested: the verdicts are worked out,
/// the chosen line is stored ready to draw, and Settings reports what
/// share of the map it would account for. Turning it on is this one
/// value, once the guesser earns it. All three bad fills were park paths,
/// where the network offers parallel ways round and the pedometer cannot
/// tell them apart; that is the thing to fix, rather than this flag.
enum GapDrawing {
    static let isOn = false

    /// What the test measured, so the number and the switch cannot drift
    /// apart silently.
    static let measuredAccuracy = 0.87
    static let required = 0.95
}

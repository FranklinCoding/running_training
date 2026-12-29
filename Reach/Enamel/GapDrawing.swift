import Foundation

/// Whether guessed routes are drawn on the map at all.
///
/// The decision was: draw them, but only once at least 95% of the routes
/// the guesser chooses to fill in are right.
///
/// Judged on fresh ground — 1,338 cuts across all five boroughs, on seeds
/// and shapes never used to tune anything, in `GapFillingFieldTests`. It
/// fills 151 of them and 140 are correct, counting correct as at least
/// 95% of the drawn line lying on the street actually walked. That is
/// 92.7%, so this stays off.
///
/// The shape of the result is worth keeping in view. Routes that never
/// turn clear the bar nearly on their own, at 33 of 34, and a single turn
/// manages 32 of 34. Detours are the worst at 19 of 22. A rule of "fill
/// nothing that turns a corner" would pass, and is the next thing to try,
/// but it has not been measured on ground of its own and so it is not in.
///
/// Everything behind this switch is built and tested: verdicts are worked
/// out, the stretches are stored trimmed to the gap, filled ones go into
/// the fog and the counting through the same door as walked streets while
/// unsure ones are drawn soft and counted towards nothing.
enum GapDrawing {
    static let isOn = false

    /// What the test measured, so the number and the switch cannot drift
    /// apart silently.
    static let measuredAccuracy = 0.927
    static let required = 0.95
    /// How many filled routes the figure is drawn from.
    static let measuredOn = 151
}
